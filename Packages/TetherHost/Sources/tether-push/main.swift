import Foundation
import TetherHost

// Imports the owner's APNs .p8 key into the login Keychain; see `PushKeyCLI`.
let io = PushKeyCLI.IO(
    out: { print($0) },
    err: { FileHandle.standardError.write(Data(($0.hasSuffix("\n") ? $0 : $0 + "\n").utf8)) }
)
exit(PushKeyCLI.run(Array(CommandLine.arguments.dropFirst()), io: io))
