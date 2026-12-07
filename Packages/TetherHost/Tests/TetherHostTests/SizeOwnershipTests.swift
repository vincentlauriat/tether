#if canImport(Network)
import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
import TetherTransport
@testable import TetherHost

/// E02 story 2.5 (AD-8): the client that last sent `Input` or `Resize` owns the PTY size; the host applies its size,
/// announces `size_owner` to every attached client, and keeps the size when the owner leaves.
@Suite(.serialized) struct SizeOwnershipTests {
    /// Prints `stty size` on every SIGWINCH, so each size the PTY takes shows up in the output without typing.
    static let winchProbe = "trap 'stty size' WINCH; echo probe-ready; while true; do sleep 0.05; done"

    // MARK: - The rule, on the session

    @Test func theLastInputOrResizeSenderOwnsTheSize() async throws {
        try await withRegistry { registry, _ in
            let session = try await registry.create(argv: ["/bin/sh", "-c", Self.winchProbe], cols: 80, rows: 24)
            try await waitForOutput(session, containing: "probe-ready")
            #expect(await session.info.sizeOwner == nil, "nobody owns the size before the first Input or Resize")

            await session.resize(cols: 100, rows: 30, device: "mac")
            try await waitForOutput(session, containing: "30 100")
            #expect(await session.info.sizeOwner == "mac")

            // The phone types without ever sending a size: it owns the size, the PTY keeps the Mac's.
            _ = await session.acceptInput(device: "phone", seq: 0, bytes: Data())
            #expect(await session.info.sizeOwner == "phone")
            #expect(await (session.info.cols, session.info.rows) == (100, 30))

            await session.resize(cols: 40, rows: 20, device: "phone")
            try await waitForOutput(session, containing: "20 40")

            // The Mac types again: it owns the size and the PTY takes the size it last asked for.
            _ = await session.acceptInput(device: "mac", seq: 0, bytes: Data())
            #expect(await session.info.sizeOwner == "mac")
            #expect(await (session.info.cols, session.info.rows) == (100, 30))
            try await waitUntil("the Mac's size again") {
                await session.ringText().components(separatedBy: "30 100").count == 3
            }

            await session.resize(cols: 0, rows: 10, device: "phone")
            #expect(await session.info.sizeOwner == "mac", "a zero size is ignored and claims nothing")
        }
    }

    @Test func oversizedSizesAreClamped() async throws {
        try await withRegistry { registry, _ in
            let session = try await registry.create(argv: ["/bin/sh", "-c", Self.winchProbe], cols: 65535, rows: 65535)
            try await waitForOutput(session, containing: "probe-ready")
            #expect(await (session.info.cols, session.info.rows) == (1000, 500), "SessionCreate is clamped")

            await session.resize(cols: 40, rows: 20, device: "phone")
            try await waitForOutput(session, containing: "20 40")
            await session.resize(cols: 65535, rows: 9000, device: "phone")
            try await waitForOutput(session, containing: "500 1000")
            #expect(await (session.info.cols, session.info.rows) == (1000, 500), "Resize is clamped")

            // The clamped size is the one the device claims back after another device took the size.
            await session.resize(cols: 80, rows: 24, device: "mac")
            _ = await session.acceptInput(device: "phone", seq: 0, bytes: Data())
            #expect(await (session.info.cols, session.info.rows) == (1000, 500))
            #expect(SessionActor.clampedSize(cols: 1000, rows: 500) == (1000, 500))
            #expect(SessionActor.clampedSize(cols: 0, rows: 0) == (1, 1))
        }
    }

    @Test func onlyChangesAreAnnounced() async throws {
        let updates = UpdateLog()
        try await withRegistry { registry, _ in
            let drain = Task { for await update in registry.updates { updates.append(update) } }
            defer { drain.cancel() }
            let session = try await registry.create(argv: ["/bin/sh", "-c", Self.winchProbe], cols: 80, rows: 24)
            await session.resize(cols: 100, rows: 30, device: "mac")
            try await waitUntil("two updates") { updates.count(session.id) == 2 }
            #expect(updates.take(session.id) == [SessionUpdate(sessionID: session.id, cols: 100, rows: 30),
                                                 SessionUpdate(sessionID: session.id, sizeOwner: "mac")],
                    "the size first, then the owner")
            await session.resize(cols: 100, rows: 30, device: "mac")
            _ = await session.acceptInput(device: "mac", seq: 0, bytes: Data("x".utf8))
            try await Task.sleep(for: .milliseconds(200))
            #expect(updates.take(session.id).isEmpty, "the owner repeating itself changes nothing")
            _ = await session.acceptInput(device: "phone", seq: 0, bytes: Data("y".utf8))
            try await waitUntil("owner update") { updates.count(session.id) == 1 }
            #expect(updates.take(session.id) == [SessionUpdate(sessionID: session.id, sizeOwner: "phone")])
        }
    }

    // MARK: - The Mac and a phone on one session

    @Test(.timeLimit(.minutes(1)))
    func theMacAndAPhoneTakeTurnsAndTheSizeOutlivesItsOwner() async throws {
        let host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
        let device = try DevicePairingTests.Device()
        defer { device.cleanUp() }
        let clock = TestClock()
        try await withPairingServer(host: host, clock: clock) { server, _, _, _, local in
            local.send(.hostPairingIssue(HostRequest(requestID: WireID.makeV7())))
            let answers = try await local.receive { if case .hostPairingIssued = $0 { true } else { false } }
            guard case .hostPairingIssued(let issued) = answers.last else { throw TimedOut(description: "no QR") }
            let paired = try await device.pairing(now: { clock.now }).pair(uri: issued.uri)
            let phoneID = device.identity.id

            let session = try await withClient(server) { mac, _, _ in
                try await mac.createSession(argv: ["/bin/sh", "-c", Self.winchProbe], cols: 80, rows: 24, name: "size")
            }
            let phone = HostConnection(deviceID: "ignored-for-remote", appVersion: "e2e")
            let phoneLog = EventLog(phone)
            _ = try await phone.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                        stagger: .milliseconds(50), timeout: .seconds(5))
            try await phone.attach(session.sessionID, from: 0)
            let id = session.sessionID
            try await waitUntil("probe ready") { await phoneLog.text(id).contains("probe-ready") }

            let mac = HostConnection(appVersion: "1.5.0-test")
            let macLog = EventLog(mac)
            _ = try await mac.connect(socketPath: server.socketPath)
            try await mac.attach(id, from: 0)

            // The Mac resizes: it owns the size, and both clients hear it.
            try await mac.resize(id, cols: 100, rows: 30)
            for log in [macLog, phoneLog] {
                try await log.wait("Mac owns") { Self.owner($0, id) == "local" ? true : nil }
            }
            try await waitUntil("PTY 100x30") { await phoneLog.text(id).contains("30 100") }

            // The phone resizes: it owns the size; the Mac hears it.
            try await phone.resize(id, cols: 40, rows: 20)
            for log in [macLog, phoneLog] {
                try await log.wait("phone owns") { Self.owner($0, id) == phoneID ? true : nil }
            }
            try await waitUntil("PTY 40x20") { await macLog.text(id).contains("20 40") }

            // The Mac types: it owns the size again and the PTY takes the Mac's last size.
            await mac.send(input: Data("\u{0}".utf8), to: id)
            let back = try await phoneLog.wait("Mac owns again", after: await phoneLog.count) {
                Self.owner($0, id) == "local" ? true : nil
            }
            try await waitUntil("PTY 100x30 again") {
                await phoneLog.text(id).components(separatedBy: "30 100").count == 3
            }

            // The Mac leaves: the size and the owner stay as they were (no resize storm, no hand-over).
            await mac.disconnect()
            await macLog.stop()
            let afterLeave = await phoneLog.text(id).count
            try await Task.sleep(for: .milliseconds(600))
            #expect(await phoneLog.text(id).count == afterLeave, "no SIGWINCH after the owner left")
            #expect(await phoneLog.events[(back.index + 1)...].allSatisfy { Self.owner($0, id) == nil })
            let info = try await #require(await server.registry.session(id)).info
            #expect(info.sizeOwner == "local" && info.cols == 100 && info.rows == 30)

            // The phone acts: it owns the size and gets its own size back.
            await phone.send(input: Data("\u{0}".utf8), to: id)
            try await phoneLog.wait("phone owns again", after: back.index + 1) {
                Self.owner($0, id) == phoneID ? true : nil
            }
            try await waitUntil("PTY 40x20 again") {
                await phoneLog.text(id).components(separatedBy: "20 40").count == 3
            }
            await phone.disconnect()
            await phoneLog.stop()
        }
    }

    private static func owner(_ event: ClientEvent, _ id: WireID) -> String? {
        if case .sessionUpdate(let update) = event, update.sessionID == id { return update.sizeOwner }
        return nil
    }
}

/// `SessionUpdate`s from the registry, in order.
final class UpdateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var updates: [SessionUpdate] = []

    func append(_ update: SessionUpdate) {
        lock.withLock { updates.append(update) }
    }

    func count(_ session: WireID) -> Int {
        lock.withLock { updates.filter { $0.sessionID == session && ($0.cols != nil || $0.sizeOwner != nil) }.count }
    }

    /// The updates of `session` so far (size and owner fields only), then forgets them.
    func take(_ session: WireID) -> [SessionUpdate] {
        lock.withLock {
            let mine = updates.filter { $0.sessionID == session && ($0.cols != nil || $0.sizeOwner != nil) }
            updates.removeAll()
            return mine
        }
    }
}
#endif
