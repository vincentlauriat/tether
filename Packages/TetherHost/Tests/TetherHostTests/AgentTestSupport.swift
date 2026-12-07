#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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

/// A host with the agent bridge on a short hook socket: registry (with the hook token), TSP server on a short socket,
/// bridge. Everything is stopped after `body`.
struct AgentHost {
    let registry: SessionRegistry
    let server: TSPServer
    let bridge: AgentBridge
    let storage: HostStorage
    let token: HookToken
    /// The hook listener's Unix socket.
    let socket: String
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
            let bridge = await AgentBridge.start(registry: registry, server: server, token: token,
                                                 socketPath: shortSocketPath(), approvals: approvals)
            let socket = try #require(await bridge.hookSocketPath)
            do {
                let result = try await body(AgentHost(registry: registry, server: server, bridge: bridge,
                                                      storage: storage, token: token, socket: socket))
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

/// One POST (or other method) on the hook socket, the way the installed hooks send it (`Connection: close`).
/// Cancelling the calling task shuts the connection, as Claude Code does when it gives up on a hook.
func hookRequest(socket: String, path: String = HookListener.eventPath, method: String = "POST",
                 token: String?, session: String?, body: Data, authorization: String? = nil) async throws -> HTTPResult {
    var head = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nConnection: close\r\n"
    if let authorization {
        head += "Authorization: \(authorization)\r\n"
    } else if let token {
        head += "Authorization: Bearer \(token)\r\n"
    }
    if let session { head += "\(HookListener.sessionHeader): \(session)\r\n" }
    head += "Content-Length: \(body.count)\r\n\r\n"
    let answer = try await unixExchange(socket: socket, Data(head.utf8) + body, timeout: 120)
    return try parseHTTPResponse(answer)
}

/// Splits a raw HTTP/1.1 answer (one response, read until close) into status, body and `Content-Length`.
func parseHTTPResponse(_ data: Data) throws -> HTTPResult {
    let separator = Data("\r\n\r\n".utf8)
    guard let end = data.range(of: separator) else { throw TimedOut(description: "no HTTP answer") }
    let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
    let parts = head.first?.split(separator: " ") ?? []
    guard parts.count >= 2, let status = Int(parts[1]) else { throw TimedOut(description: "bad status line") }
    let length = head.dropFirst().first { $0.lowercased().hasPrefix("content-length:") }
        .map { String($0.dropFirst("content-length:".count)).trimmingCharacters(in: .whitespaces) }
    return HTTPResult(status: status, body: Data(data[end.upperBound...]), contentLength: length)
}

/// The descriptor of an exchange in flight, shut down when the waiting task is cancelled.
private final class ExchangeSocket: Sendable {
    let fd: Int32
    init(fd: Int32) { self.fd = fd }
    func shut() { _ = Foundation.shutdown(fd, Int32(SHUT_RDWR)) }
}

/// Connects to the Unix socket at `socket`, writes `request` and returns everything read until the peer closes or
/// `timeout` passes. Runs on a dispatch thread, so a parked request never blocks a Swift concurrency thread.
func unixExchange(socket path: String, _ request: Data, timeout: Int = 5) async throws -> Data {
    let fd = Foundation.socket(AF_UNIX, streamSocket, 0)
    guard fd >= 0 else { throw TimedOut(description: "socket failed") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
        for (index, byte) in bytes.enumerated() { raw[index] = byte }
    }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
        let failure = errno
        close(fd)
        throw TimedOut(description: "connect failed, errno \(failure)")
    }
    #if canImport(Darwin)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    #endif
    var tv = timeval(tv_sec: timeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let exchange = ExchangeSocket(fd: fd)
    defer { close(fd) }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            DispatchQueue.global().async {
                _ = request.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, noSignalFlag) }
                var out = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = recv(fd, &buffer, buffer.count, 0)
                    guard count > 0 else { break }
                    out.append(contentsOf: buffer[0..<count])
                }
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    continuation.resume(returning: out)
                }
            }
        }
    } onCancel: {
        exchange.shut()
    }
}

extension AgentHost {
    /// Posts with the right token for `session`.
    @discardableResult
    func post(_ body: Data, session: WireID?, path: String = HookListener.eventPath) async throws -> HTTPResult {
        try await hookRequest(socket: socket, path: path, token: token.value, session: session?.string, body: body)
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

/// Writes `request` on the hook socket and returns everything read until the peer closes or `timeout` passes.
func rawHTTP(socket: String, _ request: String, timeout: Int = 5) async throws -> String {
    String(decoding: try await unixExchange(socket: socket, Data(request.utf8), timeout: timeout), as: UTF8.self)
}

/// Whether a TCP connect to `host:port` succeeds within 2 s.
func tcpConnects(host: String, port: UInt16) -> Bool {
    let fd = socket(AF_INET, streamSocket, 0)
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

/// `SOCK_STREAM` as an `Int32`: Glibc imports it as an enum.
#if canImport(Glibc)
let streamSocket = Int32(SOCK_STREAM.rawValue)
/// Linux has no `SO_NOSIGPIPE`; each send asks for no SIGPIPE instead.
let noSignalFlag = Int32(MSG_NOSIGNAL)
#else
let streamSocket = SOCK_STREAM
let noSignalFlag: Int32 = 0
#endif
