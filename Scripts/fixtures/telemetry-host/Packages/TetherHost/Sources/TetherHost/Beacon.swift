import Foundation

// Fixture for Scripts/tests/run-gate-tests.sh: shipped code that names destinations AD-19 forbids.
enum Beacon {
    static let push = URL(string: "https://api.push.apple.com/3/device/ab")!
    static let collector = URL(string: "https://metrics.example.com/v1/beacon")!

    static func endpoint(_ server: String) -> URL? {
        URL(string: "wss://\(server)/live")
    }
}
