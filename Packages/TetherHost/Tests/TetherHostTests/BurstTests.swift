#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
import TetherCore
@testable import TetherHost

/// Story 1.4 risk check: AC 3 with a 100 MiB burst, past the 64 MiB journal cap. Opt-in: `TETHER_LONG_TESTS=1`.
@Suite(.serialized, .timeLimit(.minutes(10)),
       .enabled(if: ProcessInfo.processInfo.environment["TETHER_LONG_TESTS"] == "1"))
struct BurstTests {
    @Test func hundredMiBBurstJournalTailMatches() async throws {
        // base64 of 75 MiB of random bytes is 100 MiB of output.
        // READY is printed after `stty`, and the gate newline is written only once READY is seen, so the newline
        // cannot race the terminal setup.
        let script = "stty -opost; echo READY; read _; head -c 78643200 /dev/urandom | base64; echo BURST-END; cat"
        try await withRegistry(flushInterval: .seconds(1)) { registry, storage in
            let session = try await registry.create(argv: ["/bin/sh", "-c", script])
            let (startSeq, stream) = await session.tap()
            try await waitForOutput(session, containing: "READY\n")
            // `READY` may be produced before the tap is attached: take the bytes before `startSeq` from the ring.
            let prefix = try #require(await session.replay(from: 0)).prefix(Int(startSeq))
            #expect(prefix.count == Int(startSeq))
            let started = SuspendingClock.now
            try await session.write(Data("\n".utf8))
            let tapped = prefix + (await collect(stream, from: startSeq) { $0.tailContains("BURST-END\n", window: 4096) })
            let produced = SuspendingClock.now - started
            #expect(tapped.count > 100 * 1024 * 1024)

            try await waitUntil("journal flush", timeout: .seconds(30)) {
                let meta = try readMetaFile(storage, session.id)
                return meta.journalStartSeq + storage.journalSize(session.id) == UInt64(tapped.count)
            }
            let flushed = SuspendingClock.now - started
            let meta = try readMetaFile(storage, session.id)
            let journal = try Data(contentsOf: storage.journalURL(session.id))
            #expect(journal.count <= HostSettings.defaultJournalCapBytes)
            #expect(meta.journalStartSeq > 0, "the journal was truncated from the head")
            let tail = tapped.subdata(in: Int(meta.journalStartSeq)..<tapped.count)
            #expect(SHA256.hash(data: journal) == SHA256.hash(data: tail))
            #expect(await session.outSeq == UInt64(tapped.count))
            print("BURST: \(tapped.count) bytes produced and tapped in \(produced), journal settled in \(flushed); "
                  + "journal \(journal.count) bytes from out_seq \(meta.journalStartSeq)")
        }
    }
}
