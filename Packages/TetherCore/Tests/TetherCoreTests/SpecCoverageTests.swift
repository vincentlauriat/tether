import Foundation
import Testing
@testable import TetherCore

/// Keeps `docs/protocol/tsp-v1.md` and the code in step: every message type and error code appears in the spec
/// with its exact code, direction and lane.
@Suite struct SpecCoverageTests {
    static func specText() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("docs/protocol/tsp-v1.md"), encoding: .utf8)
    }

    @Test func everyMessageTypeHasACatalogueRow() throws {
        let spec = try Self.specText()
        for type in MessageType.allCases {
            let code = "0x" + String(format: "%04X", type.rawValue)
            let dir = switch type.direction {
            case .clientToHost: "C→H"
            case .hostToClient: "H→C"
            case .both: "both"
            }
            let lane = switch type.lane {
            case .control: "control"
            case .input: "input"
            case .bulk: "bulk"
            }
            let encoding = type.isData ? "data" : "JSON"
            let row = "| \(code) | \(type.name) | \(dir) | \(lane) | \(encoding) |"
            #expect(spec.contains(row), "missing or stale catalogue row: \(row)")
        }
    }

    @Test func everyErrorCodeIsDocumented() throws {
        let spec = try Self.specText()
        for error in TetherError.allCases {
            let row = "| `\(error.wireCode)` | \(error.isFatal ? "yes" : "no") |"
            #expect(spec.contains(row), "missing or stale error row: \(row)")
        }
    }

    @Test func everyRequiredKeyIsDocumented() throws {
        let spec = try Self.specText()
        for type in MessageSamples.controlTypes {
            for key in MessageSamples.requiredKeys(type) {
                #expect(spec.contains(key), "\(type.name).\(key) not in spec")
            }
        }
    }
}
