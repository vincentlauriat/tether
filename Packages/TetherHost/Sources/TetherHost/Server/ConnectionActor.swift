import Foundation
#if canImport(os)
import os
#endif
import TetherCore
import TetherTransport

/// Who a connection speaks for, and the rules that follow from it.
enum ConnectionKind: Sendable, Equatable {
    /// The local Unix socket: the implicit device `local` (AD-3); `host.*` allowed; no liveness watchdog.
    case local
    /// A mutual-TLS TCP peer (AD-5, AD-9) whose verified SPKI gives `deviceID`. `Hello.device_id` must match it,
    /// `host.*` is refused with `host.local_only`, and a silent peer is closed after the liveness timeout. A
    /// `PairComplete` instead of `Hello` re-pairs the device under its pin `devicePin` (`pairing-v1.md` §3).
    case remote(deviceID: String, devicePin: Data, liveness: Liveness)
    /// An unknown TLS peer admitted while a pairing code is live (story 1.9): its first and only frame must be
    /// `PairComplete`; the host answers and closes. No Hello, no sessions, no `host.*`.
    case pairing(devicePin: Data, liveness: Liveness)

    var deviceID: String {
        switch self {
        case .local: "local"
        case .remote(let deviceID, _, _): deviceID
        case .pairing(let pin, _): PeerID.of(spkiHash: pin)
        }
    }

    /// A paired remote connection of `deviceID`.
    func isRemoteDevice(_ deviceID: String) -> Bool {
        if case .remote(let id, _, _) = self { return id == deviceID }
        return false
    }

    var liveness: Liveness? {
        switch self {
        case .local: nil
        case .remote(_, _, let liveness), .pairing(_, let liveness): liveness
        }
    }
}

/// What a connection hands back to the server: local `host.*` requests and pairing attempts.
struct ConnectionHooks: Sendable {
    /// Answers a `host.*` request from the local socket; `nil` means "no handler" (ignored).
    var hostRequest: @Sendable (TSPMessage) async -> TSPMessage?
    /// Checks a `PairComplete` from a pairing-mode connection.
    var pairComplete: @Sendable (PairComplete, Data) async -> Result<PairAccepted, PairingError>
    /// The event head and the replay for a `Hello.ev_ack` (`docs/contracts/agent-events-v1.md` §5).
    var eventReplay: @Sendable (UInt64?) async -> AgentEventLog.Replay = ConnectionHooks.noEvents
    /// Records a `PushRegister` from the paired remote device named by the first argument (E03 story 4).
    var pushRegister: @Sendable (String, PushRegister) async -> Void = { _, _ in }
    /// An `ApprovalAnswer` from the device named by the first argument; returns the error to send back, if any.
    var approvalAnswer: @Sendable (String, ApprovalAnswer) async -> ProtocolError? = { _, answer in
        ProtocolError(.approvalNotPending, message: "no approval is pending", ref: answer.requestID.string)
    }
    /// The approvals still pending, sent right after `Welcome` (TSP §9); they count as seen by that device.
    var pendingApprovals: @Sendable (String) async -> [ApprovalRequest] = { _ in [] }
    /// A paired remote device completed `Hello`/`Welcome` (its `last_seen_at` in `host.devices`).
    var deviceSeen: @Sendable (String) async -> Void = { _ in }
    /// The machine's current addresses for `Welcome.host_addrs` (remote connections only).
    var hostAddresses: @Sendable () async -> [String] = { [] }

    static let none = ConnectionHooks(hostRequest: { _ in nil }, pairComplete: { _, _ in .failure(.noLiveCode) })

    /// No event log: the head is 0, and only `ev_ack` 0 (or none) is inside the empty ring.
    static let noEvents: @Sendable (UInt64?) async -> AgentEventLog.Replay = { ack in
        AgentEventLog.Replay(next: 0, events: (ack ?? 0) == 0 ? [] : nil)
    }
}

/// Liveness of a remote connection (AD-5): the host pings every `pingInterval` and closes a connection that has
/// received no frame for `timeout`.
public struct Liveness: Sendable, Equatable {
    public var timeout: Duration
    public var pingInterval: Duration

    public static let `default` = Liveness(timeout: .seconds(25), pingInterval: .seconds(10))

    public init(timeout: Duration, pingInterval: Duration) {
        self.timeout = timeout
        self.pingInterval = pingInterval
    }
}

/// One TSP peer: the local Unix socket (the implicit device `local`, AD-3) or a mutual-TLS device (AD-5).
///
/// - Reader: decodes frames with `FrameDecoder`; any decoder error is terminal (`Error{fatal}`, then close).
/// - Writer: drains a `LaneQueue` one frame per socket write, control before input before bulk (AD-6).
/// - Attachments: one pull loop per attached session over the session's ring (`SessionActor.read(from:maxBytes:)`),
///   enqueuing at most one window of bulk while the connection's queued bulk is below one window. A stalled
///   client costs the host no memory beyond the ring and two windows.
/// - Each attachment carries a generation; it may enqueue only while it is the session's current attachment, so a
///   detached or replaced attachment can never interleave with the next one.
actor ConnectionActor {
    /// Time a fatal `Error` frame gets to reach the peer before the socket is closed anyway.
    static let fatalCloseGrace: Duration = .seconds(2)
    /// Encoded control and input frames queued (the one being written included) past which a peer that is not
    /// reading is cut off: replies to its own requests (`Pong`, `InputAck`, `Error`) must not grow without bound.
    /// The `Hello` burst (`Welcome`, the event replay, the pending approvals) is not counted: the host's own state
    /// bounds it.
    static let maxQueuedControlBytes = 1024 * 1024
    /// The cut applies only while one socket write has been in flight this long: a peer that reads, however slowly
    /// (a cellular link draining a replay), keeps completing writes. Shorter than the 25 s liveness timeout, longer
    /// than its 10 s ping interval.
    static let controlStallGrace: Duration = .seconds(10)
    /// Past this much counted, the connection is closed whatever the writer's progress: above 32 pending approvals of
    /// 512 KiB each.
    static let hardQueuedControlBytes = 32 * 1024 * 1024

    nonisolated let id: UInt64
    nonisolated let kind: ConnectionKind
    /// The device this connection speaks for: `local` on the Unix socket, the SPKI-derived id over TLS.
    nonisolated var deviceID: String { kind.deviceID }

    private let socket: any TSPByteStream
    /// `Welcome.host_id`.
    private let hostID: String
    private let registry: SessionRegistry
    private let configuration: TSPServerConfiguration
    private let metrics: ResumeMetrics
    private let onClose: @Sendable (UInt64) async -> Void
    private let onSessionsChanged: @Sendable () async -> Void
    private let hooks: ConnectionHooks
    private let logger = Logger(subsystem: TetherConstants.logSubsystem, category: "server")

    private var queue = LaneQueue()
    /// Side data of every queued message, per lane, in the same FIFO order as `queue`.
    private var frameInfo: [[FrameInfo]] = Lane.allCases.map { _ in [] }
    private var writerWaiter: CheckedContinuation<Void, Never>?
    private var helloDone = false
    /// Broadcasts that arrived while `Hello` was being answered; delivered right after `Welcome` and the replay.
    private var helloPending: [TSPMessage]?
    /// The next `ev_seq` this connection may send; earlier events were replayed or predate `Welcome`.
    private var evNext: UInt64?
    /// A pairing connection has had its one `PairComplete`.
    private var answeredPairing = false
    private var closing = false
    private var closed = false

    private var bulkBacklogBytes = 0
    /// Encoded bytes of the control and input frames queued or being written.
    private var queuedControlBytes = 0
    /// Control and input frames queued or being written.
    private var queuedControlFrames = 0
    /// When the socket write in flight started; `nil` between writes.
    private var writeStartedAt: SuspendingClock.Instant?
    private var backlogWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var attachments: [WireID: Attachment] = [:]
    private var nextGeneration: UInt64 = 0
    private var pendingResumes: [UInt64: ResumeMetrics.Interval] = [:]
    private var nextResumeToken: UInt64 = 0
    private var tasks: [Task<Void, Never>] = []
    /// When the last frame arrived (remote liveness).
    private var lastFrameAt = SuspendingClock.now
    private var nextPingID: UInt64 = 0

    // Test counters.
    /// Bulk frames whose write started (`Output`, `Replay`, `Snapshot*`).
    private(set) var bulkFramesStarted: UInt64 = 0
    /// Most bulk frames started between a control frame's enqueue and the start of its write (AD-6: ≤ 1).
    private(set) var maxBulkFramesAheadOfControl: UInt64 = 0
    /// Control frames written.
    private(set) var controlFramesWritten = 0
    /// Most bulk data bytes ever queued at once (bounded by two windows).
    private(set) var maxBulkBacklogBytes = 0

    private struct FrameInfo {
        /// `bulkFramesStarted` when a control frame was enqueued.
        var controlStamp: UInt64?
        /// Data bytes this bulk frame adds to the backlog.
        var bulkBytes = 0
        /// A resume that ends when this frame has been written.
        var resumeToken: UInt64?
        /// Close the connection once this frame has been written (the answer on a pairing connection).
        var closeAfter = false
        /// A control or input frame, encoded when it was queued.
        var encoded: Data?
        /// `encoded` counts toward `queuedControlBytes` (every control and input frame but the `Hello` burst).
        var counted = false
    }

    private struct Attachment {
        var generation: UInt64
        var task: Task<Void, Never>
    }

    init(id: UInt64, socket: any TSPByteStream, kind: ConnectionKind = .local, hostID: String? = nil,
         registry: SessionRegistry, configuration: TSPServerConfiguration,
         metrics: ResumeMetrics, onClose: @escaping @Sendable (UInt64) async -> Void,
         onSessionsChanged: @escaping @Sendable () async -> Void, hooks: ConnectionHooks = .none) {
        self.id = id
        self.socket = socket
        self.kind = kind
        self.hostID = hostID ?? configuration.hostID
        self.registry = registry
        self.configuration = configuration
        self.metrics = metrics
        self.onClose = onClose
        self.onSessionsChanged = onSessionsChanged
        self.hooks = hooks
    }

    func start() {
        tasks.append(Task { await self.readerLoop() })
        tasks.append(Task { await self.writerLoop() })
        if let liveness = kind.liveness {
            lastFrameAt = .now
            tasks.append(Task { await self.watchdogLoop(liveness.timeout) })
            if case .remote = kind {
                tasks.append(Task { await self.pingLoop(liveness.pingInterval) })
            }
        }
    }

    /// Queues a control frame (`SessionUpdate`, `SessionList`, `Event`) once `Hello` is answered; frames sent while it
    /// is being answered follow `Welcome`.
    func send(_ message: TSPMessage) {
        guard helloDone else { return }
        if helloPending != nil {
            helloPending?.append(message)
            return
        }
        deliver(message)
    }

    /// Enqueues a broadcast; an `Event` only when it is the next one this connection has not sent yet.
    private func deliver(_ message: TSPMessage, counted: Bool = true) {
        if case .event(let event) = message {
            guard let next = evNext, event.evSeq >= next else { return }
            evNext = event.evSeq &+ 1
        }
        enqueue(message, counted: counted)
    }

    /// Closes the socket and stops every task.
    func close() {
        closeNow()
    }

    var isClosed: Bool { closed }

    /// Past `Hello`: a message sent now reaches the peer (queued, or right after `Welcome`).
    var isReady: Bool { helloDone && !closing && !closed }

    // MARK: - Reader

    private func readerLoop() async {
        var decoder = FrameDecoder()
        while !closing, !closed {
            guard let data = await socket.read() else {
                closeNow()
                return
            }
            decoder.append(data)
            while !closing, !closed {
                let message: TSPMessage?
                do {
                    message = try decoder.next()
                } catch {
                    fail(error, "undecodable frame")
                    return
                }
                guard let message else { break }
                lastFrameAt = .now
                await handle(message)
            }
        }
    }

    private func handle(_ message: TSPMessage) async {
        if case .pairing(let devicePin, _) = kind {
            await handlePairing(message, devicePin: devicePin)
            return
        }
        guard helloDone else {
            // A device the host still pins but that forgot the host scans a new QR: its first frame is
            // `PairComplete` on a normal connection. Treated exactly as on a pairing connection (re-pair).
            if case .remote(_, let devicePin, _) = kind, case .pairComplete = message {
                await handlePairing(message, devicePin: devicePin)
                return
            }
            guard case .hello(let hello) = message else {
                fail(.unauthorized, "Hello must be the first frame")
                return
            }
            await handleHello(hello)
            return
        }
        switch message {
        case .hello:
            fail(.unauthorized, "Hello was already received")
        case .ping(let ping):
            enqueue(.pong(Pong(echoing: ping)))
        case .pong:
            break
        case .pairComplete:
            fail(.unauthorized, "PairComplete is allowed only on a pairing connection")
        case .error(let error):
            logger.notice("peer sent \(error.code, privacy: .public) (fatal: \(error.fatal, privacy: .public))")
            if error.fatal { closeNow() }
        case .sessionCreate(let create):
            await handleCreate(create)
        case .sessionKill(let kill):
            if !(await registry.kill(kill.sessionID)) { notFound(kill.sessionID) }
        // Both wait for a running session to end (up to the kill grace): off the read loop, so input and resizes to
        // other sessions on this connection keep flowing. Answers carry their own id (`ref`, `request_id`).
        case .sessionRemove(let remove):
            Task { await self.handleRemove(remove) }
        case .sessionRestart(let restart):
            Task { await self.handleRestart(restart) }
        // Reading a large or slow (network) folder stays off the read loop too.
        case .folderList(let request):
            Task { await self.handleFolderList(request) }
        case .attach(let attach):
            await startAttachment(attach.sessionID, from: attach.fromOutSeq, inNext: attach.inNext, trigger: .attach)
        case .detach(let detach):
            if let attachment = attachments.removeValue(forKey: detach.sessionID) {
                attachment.task.cancel()
            } else if await registry.session(detach.sessionID) == nil {
                notFound(detach.sessionID)
            }
        case .ack:
            // Output cursors matter only for the next resume, which the client states itself.
            break
        case .input(let frame):
            guard let session = await registry.session(frame.sessionID) else {
                notFound(frame.sessionID)
                return
            }
            let (_, inNext) = await session.acceptInput(device: deviceID, seq: frame.seq, bytes: frame.bytes)
            enqueue(.inputAck(InputAck(sessionID: frame.sessionID, inNext: inNext)))
        case .approvalAnswer(let answer):
            if let error = await hooks.approvalAnswer(deviceID, answer) {
                enqueue(.error(error))
            }
        case .pushRegister(let registration):
            // Only a paired remote device has a token worth keeping; the Mac's own socket and pairing links do not.
            if case .remote = kind {
                await hooks.pushRegister(deviceID, registration)
            } else {
                logger.debug("ignored PushRegister on a connection that is not a paired device")
            }
        case .resize(let resize):
            guard let session = await registry.session(resize.sessionID) else {
                notFound(resize.sessionID)
                return
            }
            await session.resize(cols: resize.cols, rows: resize.rows, device: deviceID)
        default:
            if message.type.isHostOnly, case .remote = kind {
                // TSP §5: local-only control; answered, ignored, and the connection stays open.
                enqueue(.error(ProtocolError(.hostOnly, message: "host.* is accepted only on the local socket",
                                             ref: Self.requestID(of: message)?.string)))
            } else if message.type.isHostOnly {
                // Pairing handlers (1.9) answer; the others arrive with story 1.6: accepted and ignored.
                if let answer = await hooks.hostRequest(message) {
                    if case .error(let error) = answer, error.fatal {
                        fail(TetherError(wireCode: error.code) ?? .internalError, error.message, ref: error.ref)
                    } else {
                        enqueue(answer)
                    }
                } else {
                    logger.debug("ignored \(message.type.name, privacy: .public) (no handler yet)")
                }
            } else {
                logger.debug("ignored \(message.type.name, privacy: .public) from the client")
            }
        }
    }

    /// A pairing-mode connection: one `PairComplete`, one answer, close (`pairing-v1.md` §3).
    private func handlePairing(_ message: TSPMessage, devicePin: Data) async {
        guard case .pairComplete(let request) = message, !answeredPairing else {
            fail(.unauthorized, "a pairing connection accepts only one PairComplete")
            return
        }
        answeredPairing = true
        switch await hooks.pairComplete(request, devicePin) {
        case .success(let accepted):
            guard !closing, !closed else { return }
            var info = FrameInfo()
            info.closeAfter = true
            push(.pairAccepted(accepted), info)
            closing = true
            tasks.append(Task {
                try? await Task.sleep(for: Self.fatalCloseGrace)
                self.closeNow()
            })
        case .failure(let error):
            fail(.pairingFailed, error.message)
        }
    }

    private func handleHello(_ hello: Hello) async {
        let proto: UInt16
        do {
            proto = try VersionNegotiation.negotiate(hello)
        } catch {
            fail(error, "no common protocol version (host supports \(VersionNegotiation.hostSupported))")
            return
        }
        switch kind {
        case .local:
            if hello.deviceID != deviceID {
                logger.debug("Hello device_id ignored: the Unix socket is the local device")
            }
        case .remote, .pairing:
            // TSP §6: `device_id` must match the TLS SPKI the handshake verified.
            guard hello.deviceID == deviceID else {
                fail(.unauthorized, "Hello device_id does not match the TLS identity")
                return
            }
        }
        helloDone = true
        helloPending = []
        let replay = await hooks.eventReplay(hello.evAck)
        let sessions = await registry.list()
        // The `Hello` burst is not counted toward the control backlog (`maxQueuedControlBytes`).
        // A remote device keeps its stored addresses current from `host_addrs` (the Mac changed network).
        var addresses: [String]?
        if case .remote = kind {
            let current = await hooks.hostAddresses()
            addresses = current.isEmpty ? nil : current
        }
        enqueue(.welcome(Welcome(proto: proto, hostID: hostID, hostVersion: configuration.hostVersion,
                                 sessions: sessions, evSeq: replay.next, hostName: configuration.hostName,
                                 hostAddresses: addresses, features: Self.features)),
                counted: false)
        if case .remote = kind {
            await hooks.deviceSeen(deviceID)
        }
        if let events = replay.events {
            for event in events {
                enqueue(.event(event), counted: false)
            }
        } else {
            // TSP §8: a client older than the ring gets a fresh SessionList instead of the missed events.
            enqueue(.sessionList(SessionList(sessions: sessions)), counted: false)
        }
        evNext = replay.next
        // TSP §9: pending approvals follow Welcome and the event replay, so a stale card becomes live again.
        for request in await hooks.pendingApprovals(deviceID) {
            enqueue(.approvalRequest(request), counted: false)
        }
        let pending = helloPending ?? []
        helloPending = nil
        for message in pending {
            deliver(message, counted: false)
        }
        for cursor in hello.resume {
            await startAttachment(cursor.sessionID, from: cursor.outAck, inNext: cursor.inNext, trigger: .hello)
        }
    }

    private func handleCreate(_ create: SessionCreate) async {
        let argv = configuration.launch(create.argv)
        let session: SessionActor
        do {
            session = try await registry.create(argv: argv, cwd: create.cwd, cols: create.cols, rows: create.rows,
                                                name: create.name)
        } catch .registryClosed {
            // The host is stopping: the connection closes next, which ends the client's wait.
            return
        } catch {
            // Not a protocol fault (a folder or program that is not there): answered, and the connection carries on.
            enqueue(.error(ProtocolError(.sessionLaunchFailed,
                                         message: "session could not be created: \(Self.describe(error))",
                                         ref: create.requestID.string)))
            return
        }
        enqueue(.sessionCreated(SessionCreated(requestID: create.requestID, session: await session.info)))
        await onSessionsChanged()
    }

    /// A `FolderList` is being read on this connection (`handleFolderList`).
    private var readingFolder = false

    /// What this host accepts beyond TSP v1's base, listed in `Welcome.features`.
    static let features = [HostFeature.sessionCreate, HostFeature.sessionRemove, HostFeature.sessionRestart,
                           HostFeature.folderList]

    private func handleRemove(_ remove: SessionRemove) async {
        if await registry.remove(remove.sessionID) {
            await onSessionsChanged()
        } else {
            notFound(remove.sessionID)
        }
    }

    private func handleRestart(_ restart: SessionRestart) async {
        let session: SessionActor?
        do {
            session = try await registry.restart(restart.sessionID, cols: restart.cols, rows: restart.rows)
        } catch .registryClosed {
            // The host is stopping: the connection closes next, which ends the client's wait.
            return
        } catch {
            // Not a protocol fault: the old session stays (ended) and the connection carries on.
            enqueue(.error(ProtocolError(.sessionLaunchFailed,
                                         message: "session could not be restarted: \(Self.describe(error))",
                                         ref: restart.requestID.string)))
            await onSessionsChanged()
            return
        }
        guard let session else {
            // `ref` is the request, so the client's pending restart ends (it waits on `request_id`).
            enqueue(.error(ProtocolError(.sessionNotFound, message: "no session with this id",
                                         ref: restart.requestID.string)))
            return
        }
        enqueue(.sessionCreated(SessionCreated(requestID: restart.requestID, session: await session.info)))
        await onSessionsChanged()
    }

    private func handleFolderList(_ request: FolderList) async {
        // One read at a time per connection: a folder that hangs (network mount, privacy prompt) holds one thread,
        // and a device retrying cannot pile up more.
        guard !readingFolder else {
            enqueue(.error(ProtocolError(.folderUnreadable, message: "another folder is still being read",
                                         ref: request.requestID.string)))
            return
        }
        readingFolder = true
        defer { readingFolder = false }
        switch await FolderLister.listOffPool(request.path) {
        case .success(let listing):
            enqueue(.folderListing(FolderLister.fitted(FolderListing(requestID: request.requestID, path: listing.path,
                                                                     folders: listing.folders,
                                                                     truncated: listing.truncated))))
        case .failure(let failure):
            enqueue(.error(ProtocolError(.folderUnreadable, message: "cannot list \(failure.path)",
                                         ref: request.requestID.string)))
        }
    }

    private static func describe(_ error: HostSessionError) -> String {
        switch error {
        case .emptyCommand: "empty command"
        case .executableNotFound: "executable not found"
        case .invalidWorkingDirectory: "working directory is not a directory"
        case .spawnFailed(let code): "spawn failed (errno \(code))"
        case .sessionExited: "session exited"
        case .registryClosed: "host is shutting down"
        case .storage(_, let code): "storage error (errno \(code))"
        }
    }

    private func notFound(_ id: WireID) {
        enqueue(.error(ProtocolError(.sessionNotFound, message: "no live session with this id", ref: id.string)))
    }

    // MARK: - Attachments

    private func startAttachment(_ sessionID: WireID, from: UInt64, inNext: UInt64,
                                 trigger: ResumeMetrics.Trigger) async {
        guard let session = await registry.session(sessionID) else {
            notFound(sessionID)
            return
        }
        attachments.removeValue(forKey: sessionID)?.task.cancel()
        let hostInNext = await session.inputCursor(device: deviceID, seed: inNext)
        enqueue(.inputAck(InputAck(sessionID: sessionID, inNext: hostInNext)))
        nextGeneration += 1
        let generation = nextGeneration
        nextResumeToken += 1
        let token = nextResumeToken
        pendingResumes[token] = metrics.begin(sessionID: sessionID, deviceID: deviceID, fromOutSeq: from,
                                              trigger: trigger)
        let window = configuration.bulkWindow
        let task = Task {
            await Self.runAttachment(connection: self, session: session, from: from, generation: generation,
                                     resumeToken: token, window: window)
            self.attachmentEnded(sessionID, generation: generation, resumeToken: token)
        }
        attachments[sessionID] = Attachment(generation: generation, task: task)
    }

    private func attachmentEnded(_ sessionID: WireID, generation: UInt64, resumeToken: UInt64) {
        if attachments[sessionID]?.generation == generation {
            attachments[sessionID] = nil
        }
        // A resume whose first frame never went out (detached, session gone) records nothing.
        if pendingResumes[resumeToken] != nil, !isTokenQueued(resumeToken) {
            pendingResumes[resumeToken] = nil
        }
    }

    private func isTokenQueued(_ token: UInt64) -> Bool {
        frameInfo.contains { $0.contains { $0.resumeToken == token } }
    }

    /// The pull loop of one attachment (TSP §8): replay or snapshot, then live output, window by window.
    private static func runAttachment(connection: ConnectionActor, session: SessionActor, from: UInt64,
                                      generation: UInt64, resumeToken: UInt64, window: Int) async {
        let sessionID = session.id
        var token: UInt64? = resumeToken
        var next = from
        var replayEnd = from
        var start = await session.attachStart(from: from)
        while true {
            // Start (or restart, after falling out of the ring): replay or snapshot, then at least one Replay frame.
            switch start {
            case .replay(let replayFrom, let head):
                next = replayFrom
                replayEnd = head
            case .snapshot(let snapshot):
                guard await sendSnapshot(snapshot, sessionID: sessionID, connection: connection,
                                         generation: generation, token: token, window: window) else { return }
                token = nil
                next = snapshot.snapSeq
                replayEnd = snapshot.snapSeq
            }
            if next == replayEnd {
                // Nothing missed: an empty Replay tells the client the resume is complete.
                let marker = TSPMessage.replay(DataFrame(sessionID: sessionID, seq: next, bytes: Data()))
                guard await connection.enqueueBulk([marker], sessionID: sessionID, generation: generation,
                                                   resumeToken: token) else { return }
                token = nil
            }
            // Stream from `next`: bytes below `replayEnd` are Replay, the rest live Output.
            while true {
                guard await connection.waitForBacklog(below: window, sessionID: sessionID, generation: generation) else {
                    return
                }
                guard let data = await session.read(from: next, maxBytes: window) else {
                    // Fell out of the ring while paused: repaint and go on from the snapshot.
                    start = await session.attachStart(from: next)
                    break
                }
                if data.isEmpty {
                    guard await session.waitForOutput(beyond: next) else { return }
                    continue
                }
                let frames: [TSPMessage]
                do {
                    frames = try Self.dataFrames(sessionID: sessionID, from: next, bytes: data, replayEnd: replayEnd)
                } catch {
                    return
                }
                guard await connection.enqueueBulk(frames, sessionID: sessionID, generation: generation,
                                                   resumeToken: token) else { return }
                token = nil
                next += UInt64(data.count)
            }
        }
    }

    private static func dataFrames(sessionID: WireID, from: UInt64, bytes: Data,
                                   replayEnd: UInt64) throws(TetherError) -> [TSPMessage] {
        let replayCount = from < replayEnd ? Int(min(UInt64(bytes.count), replayEnd - from)) : 0
        var frames: [TSPMessage] = []
        if replayCount > 0 {
            frames += try DataChunker.frames(sessionID: sessionID, startSeq: from, bytes: Data(bytes.prefix(replayCount)))
                .map(TSPMessage.replay)
        }
        if replayCount < bytes.count {
            frames += try DataChunker.frames(sessionID: sessionID, startSeq: from + UInt64(replayCount),
                                             bytes: Data(bytes.dropFirst(replayCount)))
                .map(TSPMessage.output)
        }
        return frames
    }

    /// `SnapshotBegin`, the repaint as `SnapshotChunk`s (offsets from 0) window by window, `SnapshotEnd`.
    private static func sendSnapshot(_ snapshot: ScreenSnapshot, sessionID: WireID, connection: ConnectionActor,
                                     generation: UInt64, token: UInt64?, window: Int) async -> Bool {
        let repaint = snapshot.repaint
        let begin = TSPMessage.snapshotBegin(SnapshotBegin(sessionID: sessionID, snapSeq: snapshot.snapSeq,
                                                           cols: snapshot.cols, rows: snapshot.rows,
                                                           totalBytes: UInt64(repaint.count),
                                                           lineFeeds: snapshot.lineFeeds))
        guard await connection.enqueueBulk([begin], sessionID: sessionID, generation: generation,
                                           resumeToken: token) else { return false }
        var offset = 0
        while offset < repaint.count {
            guard await connection.waitForBacklog(below: window, sessionID: sessionID, generation: generation) else {
                return false
            }
            let end = min(offset + window, repaint.count)
            let part = repaint.subdata(in: (repaint.startIndex + offset)..<(repaint.startIndex + end))
            guard let chunks = try? DataChunker.frames(sessionID: sessionID, startSeq: UInt64(offset), bytes: part),
                  await connection.enqueueBulk(chunks.map(TSPMessage.snapshotChunk), sessionID: sessionID,
                                               generation: generation, resumeToken: nil) else { return false }
            offset = end
        }
        let finish = TSPMessage.snapshotEnd(SnapshotEnd(sessionID: sessionID, snapSeq: snapshot.snapSeq))
        return await connection.enqueueBulk([finish], sessionID: sessionID, generation: generation, resumeToken: nil)
    }

    /// Queues bulk frames of the session's current attachment. False when `generation` is stale or the connection
    /// is closing: the attachment stops.
    fileprivate func enqueueBulk(_ messages: [TSPMessage], sessionID: WireID, generation: UInt64,
                                 resumeToken: UInt64?) -> Bool {
        guard !closing, !closed, attachments[sessionID]?.generation == generation else { return false }
        for (index, message) in messages.enumerated() {
            var info = FrameInfo()
            switch message {
            case .output(let frame), .replay(let frame), .snapshotChunk(let frame):
                info.bulkBytes = frame.bytes.count
            default:
                break
            }
            if index == 0 { info.resumeToken = resumeToken }
            bulkBacklogBytes += info.bulkBytes
            maxBulkBacklogBytes = max(maxBulkBacklogBytes, bulkBacklogBytes)
            push(message, info)
        }
        return true
    }

    /// Waits while the connection's queued bulk is at or above `limit`. False when the attachment is stale, the
    /// connection is closing or the task is cancelled.
    fileprivate func waitForBacklog(below limit: Int, sessionID: WireID, generation: UInt64) async -> Bool {
        while bulkBacklogBytes >= limit {
            guard isCurrent(sessionID, generation), !Task.isCancelled else { return false }
            let key = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || closing || closed {
                        continuation.resume()
                    } else {
                        backlogWaiters[key] = continuation
                    }
                }
            } onCancel: {
                Task { await self.releaseBacklogWaiter(key) }
            }
        }
        return isCurrent(sessionID, generation) && !Task.isCancelled
    }

    private func isCurrent(_ sessionID: WireID, _ generation: UInt64) -> Bool {
        !closing && !closed && attachments[sessionID]?.generation == generation
    }

    private func releaseBacklogWaiter(_ key: UUID) {
        backlogWaiters.removeValue(forKey: key)?.resume()
    }

    private func releaseAllBacklogWaiters() {
        let waiters = backlogWaiters.values
        backlogWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - Writer

    /// Queues `message`. `counted: false` is for the `Hello` burst, which the host's own state bounds.
    private func enqueue(_ message: TSPMessage, counted: Bool = true) {
        guard !closing, !closed else { return }
        var info = FrameInfo()
        if message.lane == .control {
            info.controlStamp = bulkFramesStarted
        }
        if message.lane != .bulk {
            let frame: Data
            do {
                frame = try message.encodedFrame()
            } catch {
                logger.fault("cannot encode \(message.type.name, privacy: .public): \(error.wireCode, privacy: .public)")
                return
            }
            info.encoded = frame
            if counted {
                info.counted = true
                queuedControlBytes += frame.count
                queuedControlFrames += 1
                if controlBacklogExceeded() {
                    logger.notice("closing connection: \(self.queuedControlBytes) bytes of control frames unread")
                    closeNow()
                    return
                }
            }
        }
        push(message, info)
    }

    /// The peer stopped reading: more than `maxQueuedControlBytes` counted in more than one frame while one write has
    /// been in flight for `controlStallGrace`, or more than `hardQueuedControlBytes` at all.
    private func controlBacklogExceeded() -> Bool {
        if queuedControlBytes > Self.hardQueuedControlBytes { return true }
        guard queuedControlBytes > Self.maxQueuedControlBytes, queuedControlFrames > 1,
              let writeStartedAt else { return false }
        return SuspendingClock.now - writeStartedAt >= Self.controlStallGrace
    }

    private func push(_ message: TSPMessage, _ info: FrameInfo) {
        queue.enqueue(message)
        frameInfo[message.lane.rawValue].append(info)
        if let waiter = writerWaiter {
            writerWaiter = nil
            waiter.resume()
        }
    }

    private func writerLoop() async {
        while !closed {
            guard let message = queue.dequeue() else {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if closed || !queue.isEmpty {
                        continuation.resume()
                    } else {
                        writerWaiter = continuation
                    }
                }
                continue
            }
            let info = frameInfo[message.lane.rawValue].removeFirst()
            switch message.lane {
            case .bulk:
                bulkFramesStarted += 1
            case .control:
                controlFramesWritten += 1
                if let stamp = info.controlStamp {
                    maxBulkFramesAheadOfControl = max(maxBulkFramesAheadOfControl, bulkFramesStarted - stamp)
                }
            case .input:
                break
            }
            let frame: Data
            if let encoded = info.encoded {
                frame = encoded
            } else {
                do {
                    frame = try message.encodedFrame()
                } catch {
                    logger.fault("cannot encode \(message.type.name, privacy: .public): \(error.wireCode, privacy: .public)")
                    finishBulk(info)
                    continue
                }
            }
            writeStartedAt = .now
            do {
                try await socket.write(frame)
            } catch {
                closeNow()
                return
            }
            writeStartedAt = nil
            finishBulk(info)
            if info.counted, let encoded = info.encoded {
                // `fail` may have reset the counts while this frame was being written.
                queuedControlBytes = max(queuedControlBytes - encoded.count, 0)
                queuedControlFrames = max(queuedControlFrames - 1, 0)
            }
            if let token = info.resumeToken, let interval = pendingResumes.removeValue(forKey: token) {
                let path: ResumeMetrics.Path = if case .snapshotBegin = message { .snapshot } else { .replay }
                metrics.end(interval, path: path)
            }
            if info.closeAfter {
                closeNow()
                return
            }
            if case .error(let error) = message, error.fatal {
                closeNow()
                return
            }
        }
    }

    private func finishBulk(_ info: FrameInfo) {
        guard info.bulkBytes > 0 else { return }
        bulkBacklogBytes -= info.bulkBytes
        releaseAllBacklogWaiters()
    }

    /// The `request_id` of a `host.*` message.
    private static func requestID(of message: TSPMessage) -> WireID? {
        switch message {
        case .hostKeyImport(let request): request.requestID
        case .hostPairingIssue(let request), .hostDeviceList(let request), .hostSettingsGet(let request),
             .hostOK(let request), .hostPairingCancel(let request), .hostPushStatusGet(let request): request.requestID
        case .hostPushStatus(let status): status.requestID
        case .hostPairingIssued(let issued): issued.requestID
        case .hostDevices(let devices): devices.requestID
        case .hostDeviceRevoke(let revoke): revoke.requestID
        case .hostSettingsSet(let settings), .hostSettings(let settings): settings.requestID
        default: nil
        }
    }

    // MARK: - Liveness (remote)

    /// Closes the connection once no frame has arrived for `timeout` (AD-5 dead peer). Measured in awake time: while the
    /// Mac sleeps it cannot read, so on wake a healthy peer's queued frames must be read before the connection is
    /// judged silent (a wall clock would drop every connection at the moment of wake).
    private func watchdogLoop(_ timeout: Duration) async {
        while !closed, !Task.isCancelled {
            let deadline = lastFrameAt + timeout
            if SuspendingClock.now >= deadline {
                logger.notice("closing connection: no frame for \(timeout, privacy: .public)")
                closeNow()
                return
            }
            try? await Task.sleep(until: deadline, clock: .suspending)
        }
    }

    /// Pings the peer every `interval` once `Hello` is done, so a live client always has a frame to answer.
    private func pingLoop(_ interval: Duration) async {
        while !closed, !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !closed, !Task.isCancelled else { return }
            if helloDone {
                nextPingID += 1
                enqueue(.ping(Ping(id: nextPingID, sentAt: Int64(Date().timeIntervalSince1970 * 1000))))
            }
        }
    }

    // MARK: - Closing

    /// Terminal error: drop everything queued, send `Error{fatal}` next, then close.
    private func fail(_ error: TetherError, _ message: String, ref: String? = nil) {
        guard !closing, !closed else { return }
        logger.notice("closing connection: \(error.wireCode, privacy: .public) (\(message, privacy: .public))")
        stopAttachments()
        queue = LaneQueue()
        frameInfo = Lane.allCases.map { _ in [] }
        bulkBacklogBytes = 0
        queuedControlBytes = 0
        queuedControlFrames = 0
        releaseAllBacklogWaiters()
        enqueue(.error(ProtocolError(code: error.wireCode, message: message, fatal: true, ref: ref)))
        closing = true
        tasks.append(Task {
            try? await Task.sleep(for: Self.fatalCloseGrace)
            self.closeNow()
        })
    }

    private func stopAttachments() {
        for attachment in attachments.values {
            attachment.task.cancel()
        }
        attachments.removeAll()
    }

    private func closeNow() {
        guard !closed else { return }
        closed = true
        closing = true
        socket.close()
        stopAttachments()
        releaseAllBacklogWaiters()
        pendingResumes.removeAll()
        if let waiter = writerWaiter {
            writerWaiter = nil
            waiter.resume()
        }
        for task in tasks { task.cancel() }
        let id = id
        let onClose = onClose
        Task { await onClose(id) }
    }
}
