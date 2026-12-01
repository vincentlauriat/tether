import Darwin
import Foundation
import Testing
import TetherCore
import TetherTransport
@testable import TetherHost

/// A sentinel placed in `tool_input`, prompts and messages; it must never reach a log line or `events.jsonl`.
let toolInputSentinel = "SENTINEL-TOOL-INPUT-7f3a9c"

/// Claude Code hook payloads as the hooks reference documents them (https://code.claude.com/docs/en/hooks, read
/// 2026-12-01), with the documented common fields. `$SID` is replaced by Claude Code's own session id.
enum RecordedPayloads {
    static let claudeSessionID = "abc123-claude"

    static func json(_ template: String) -> Data {
        Data(template.replacingOccurrences(of: "$SID", with: claudeSessionID).utf8)
    }

    static let sessionStart = json("""
    {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "hook_event_name":"SessionStart","source":"startup","model":"claude-opus-5"}
    """)
    static let userPromptSubmit = json("""
    {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "permission_mode":"default","hook_event_name":"UserPromptSubmit",
     "prompt":"Write a function \(toolInputSentinel)"}
    """)
    static let postToolUse = json("""
    {"session_id":"$SID","prompt_id":"550e8400-e29b-41d4-a716-446655440000",
     "transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "permission_mode":"default","effort":{"level":"high"},"hook_event_name":"PostToolUse","tool_name":"Write",
     "tool_input":{"file_path":"/path/to/file.txt","content":"\(toolInputSentinel)"},
     "tool_response":{"filePath":"/path/to/file.txt","type":"create"},"tool_use_id":"toolu_01ABC123","duration_ms":12}
    """)
    static let permissionRequest = json("""
    {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "permission_mode":"default","hook_event_name":"PermissionRequest","tool_name":"Bash",
     "tool_input":{"command":"rm -rf node_modules \(toolInputSentinel)","description":"Remove node_modules directory"},
     "permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}],
     "behavior":"allow","destination":"localSettings"}]}
    """)
    static func notification(_ type: String) -> Data {
        json("""
        {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
         "hook_event_name":"Notification","message":"Claude needs your permission \(toolInputSentinel)",
         "notification_type":"\(type)"}
        """)
    }
    static let stop = json("""
    {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "permission_mode":"default","hook_event_name":"Stop","stop_hook_active":false,
     "last_assistant_message":"Done. \(toolInputSentinel)","background_tasks":[],"session_crons":[]}
    """)
    static let subagentStop = json("""
    {"session_id":"$SID","transcript_path":"~/.claude/projects/p/abc123.jsonl","cwd":"/Users/owner/p",
     "permission_mode":"default","hook_event_name":"SubagentStop","stop_hook_active":false,"agent_id":"def456",
     "agent_type":"Explore","agent_transcript_path":"~/.claude/projects/p/abc123/subagents/agent-def456.jsonl",
     "last_assistant_message":"Analysis complete. \(toolInputSentinel)","background_tasks":[],"session_crons":[]}
    """)
    static let sessionEnd = json("""
    {"session_id":"$SID","transcript_path":"/Users/owner/.claude/projects/p/00893aaf.jsonl","cwd":"/Users/owner/p",
     "hook_event_name":"SessionEnd","reason":"other"}
    """)
    static let taskCreated = json("""
    {"session_id":"$SID","cwd":"/Users/owner/p","hook_event_name":"TaskCreated","task_id":"t1"}
    """)
}

/// A host with the agent bridge on an ephemeral loopback port: registry (with the hook token), TSP server on a short
/// socket, bridge. Everything is stopped after `body`.
struct AgentHost {
    let registry: SessionRegistry
    let server: TSPServer
    let bridge: AgentBridge
    let storage: HostStorage
    let token: HookToken
    let port: UInt16
}

func withAgentHost<T>(settings: HostSettings? = nil, idleSleep: IdleSleepPolicy? = nil,
                      approvals: ApprovalBroker.Configuration = ApprovalBroker.Configuration(),
                      _ body: (AgentHost) async throws -> T) async throws -> T {
    try await withTempRoot { root in
        let storage = HostStorage(root: root)
        let token = try HookToken.loadOrCreate(store: InMemoryKeyStore())
        let registry = try SessionRegistry(storage: storage, settings: settings, flushInterval: .milliseconds(200),
                                           hookToken: token, idleSleep: idleSleep)
        let configuration = TSPServerConfiguration(socketPath: shortSocketPath(), hostID: "testhost",
                                                   hostVersion: "3.1.0-test", launch: { $0 })
        let server = TSPServer(registry: registry, configuration: configuration)
        do {
            try await server.start()
            let bridge = try await AgentBridge.start(registry: registry, server: server, token: token, port: 0,
                                                     approvals: approvals)
            let port = try #require(await bridge.port)
            do {
                let result = try await body(AgentHost(registry: registry, server: server, bridge: bridge,
                                                      storage: storage, token: token, port: port))
                await bridge.stop()
                await server.stop()
                await registry.shutdown()
                return result
            } catch {
                await bridge.stop()
                throw error
            }
        } catch {
            await server.stop()
            await registry.shutdown()
            throw error
        }
    }
}

struct HTTPResult {
    var status: Int
    var body: Data
    var contentLength: String?
}

/// One POST (or other method) over URLSession to `127.0.0.1:port`.
func hookRequest(port: UInt16, path: String = HookListener.eventPath, method: String = "POST",
                 token: String?, session: String?, body: Data) async throws -> HTTPResult {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let session { request.setValue(session, forHTTPHeaderField: HookListener.sessionHeader) }
    if method != "GET" { request.httpBody = body }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    let urlSession = URLSession(configuration: configuration)
    defer { urlSession.finishTasksAndInvalidate() }
    let (data, response) = try await urlSession.data(for: request)
    let http = try #require(response as? HTTPURLResponse)
    return HTTPResult(status: http.statusCode, body: data, contentLength: http.value(forHTTPHeaderField: "Content-Length"))
}

extension AgentHost {
    /// Posts with the right token for `session`.
    @discardableResult
    func post(_ body: Data, session: WireID?, path: String = HookListener.eventPath) async throws -> HTTPResult {
        try await hookRequest(port: port, path: path, token: token.value, session: session?.string, body: body)
    }

    /// A live session running `cat` (no output of its own).
    func catSession() async throws -> SessionActor {
        try await registry.create(argv: ["/bin/cat"])
    }

    /// Every `events.jsonl` line as an object.
    func eventLines() -> [[String: Any]] {
        guard let text = try? String(contentsOf: storage.eventsURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
}

/// Writes `request` on a raw TCP socket to `127.0.0.1:port` and returns everything read until the peer closes or
/// `timeout` passes.
func rawHTTP(port: UInt16, _ request: String, timeout: TimeInterval = 5) throws -> String {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw TimedOut(description: "socket failed") }
    defer { close(fd) }
    var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard connected == 0 else { throw TimedOut(description: "connect failed, errno \(errno)") }
    let bytes = Array(request.utf8)
    _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = recv(fd, &buffer, buffer.count, 0)
        guard count > 0 else { break }
        out.append(contentsOf: buffer[0..<count])
    }
    return String(decoding: out, as: UTF8.self)
}

/// Whether a TCP connect to `host:port` succeeds within 2 s.
func tcpConnects(host: String, port: UInt16) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var tv = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr(host)
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    return result == 0
}

/// A fake idle-sleep backend that counts calls.
final class FakeAssertion: IdleSleepAssertion, @unchecked Sendable {
    private let lock = NSLock()
    private var _held = false
    private var _acquires = 0
    private var _releases = 0

    var held: Bool { lock.withLock { _held } }
    var acquires: Int { lock.withLock { _acquires } }
    var releases: Int { lock.withLock { _releases } }

    func acquire() -> Bool {
        lock.withLock {
            _acquires += 1
            _held = true
        }
        return true
    }

    func release() {
        lock.withLock {
            _releases += 1
            _held = false
        }
    }
}
