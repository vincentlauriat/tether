#if canImport(Network)
import Foundation
import Testing
#if canImport(TetherClient)
import TetherClient
#endif
import TetherCore
import TetherTransport
@testable import TetherHost

/// E02 story 2.2 against the real host: a paired phone's `HostConnection` over mutual TLS attaches to a session made
/// on the Mac, types into it exactly once, and renders a 1 MiB burst byte for byte as the host journals it.
@Suite(.serialized) struct RemoteTerminalTests {
    let host: TLSIdentity

    init() throws {
        host = try TLSIdentity.loadOrCreate(store: InMemoryKeyStore(), account: "host", commonName: "tether-host")
    }

    @Test(.timeLimit(.minutes(1)))
    func aPairedPhoneAttachesTypesOnceAndRendersABurstByteForByte() async throws {
        let device = try DevicePairingTests.Device()
        defer { device.cleanUp() }
        let clock = TestClock()
        try await withPairingServer(host: host, clock: clock) { server, _, storage, _, local in
            #expect(await server.remote?.configuration.txtRecord == ["id": host.id],
                    "Bonjour carries the host id, so phones dial only their own hosts")
            local.send(.hostPairingIssue(HostRequest(requestID: WireID.makeV7())))
            let answers = try await local.receive { if case .hostPairingIssued = $0 { true } else { false } }
            guard case .hostPairingIssued(let issued) = answers.last else { throw TimedOut(description: "no QR") }
            let paired = try await device.pairing(now: { clock.now }).pair(uri: issued.uri)

            // The Mac makes the session (iOS never does): it waits for one line, answers, then bursts ~1 MiB.
            let script = """
                IFS= read -r line; printf 'got:%s\\n' "$line"; head -c 786432 /dev/urandom | base64; \
                printf 'burst-done\\n'; sleep 30
                """
            let session = try await withClient(server) { mac, _, _ in
                try await mac.createSession(argv: ["/bin/sh", "-c", script], name: "burst")
            }

            let phone = HostConnection(deviceID: "ignored-for-remote", appVersion: "e2e")
            let log = EventLog(phone)
            let welcome = try await phone.connect(to: paired, pin: host.spkiHash, identity: device.identity,
                                                  stagger: .milliseconds(50), timeout: .seconds(5))
            #expect(welcome.sessions.contains { $0.sessionID == session.sessionID && $0.name == "burst" })
            try await phone.attach(session.sessionID, from: 0)
            await phone.send(input: Data("hello-from-iphone\r".utf8), to: session.sessionID)

            try await waitUntil("burst rendered", timeout: .seconds(30)) {
                await log.text(session.sessionID).contains("burst-done")
            }
            try await waitUntil("input acked") { await phone.unackedInputCount(session.sessionID) == 0 }
            let rendered = await log.rendered(session.sessionID)
            #expect(rendered.start == 0)
            #expect(rendered.bytes.count > 1_048_576)
            let text = String(decoding: rendered.bytes, as: UTF8.self)
            #expect(text.components(separatedBy: "got:hello-from-iphone").count == 2, "typed once, answered once")

            // The journal holds the same bytes (it flushes on a timer: wait for it to catch up).
            let journal = storage.journalURL(session.sessionID)
            try await waitUntil("journal flushed", timeout: .seconds(10)) {
                (try? Data(contentsOf: journal).count) ?? 0 >= rendered.bytes.count
            }
            let onDisk = try Data(contentsOf: journal)
            #expect(onDisk.prefix(rendered.bytes.count) == rendered.bytes, "byte-for-byte with scrollback.log")
            #expect(await phone.gapCount == 0)
            await phone.disconnect()
            await log.stop()
        }
    }
}
#endif
