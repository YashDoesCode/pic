import Foundation
import Network
import PipCore

final class PeerSession: @unchecked Sendable {
    let id = UUID()
    private let connection: NWConnection
    private let queue: DispatchQueue
    var isAuthenticated = false
    var role: ClientRole?

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func sendText(_ message: WireMessage) {
        guard let data = try? message.encode() else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func close(code: NWProtocolWebSocket.CloseCode = .protocolCode(.normalClosure), reason: String? = nil) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .close)
        meta.closeCode = code
        let data = reason?.data(using: .utf8)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
    }

    func cancel() {
        connection.cancel()
    }
}

protocol WebSocketServerDelegate: AnyObject, Sendable {
    func serverDidUpdateClientCount(_ count: Int, hasControl: Bool, hasFrames: Bool) async
    func serverDidReceiveControlMessage(_ message: WireMessage, from role: ClientRole) async
    func serverDidReceiveVideoFrame(_ frame: BinaryFrame) async
    func serverFramesSessionDidDisconnect() async
}

final class WebSocketServer: @unchecked Sendable {
    private let port: UInt16
    private let tokenStore: TokenStore
    private let queue = DispatchQueue(label: "dev.yashdoescode.pip.ws", qos: .userInitiated)
    private var listener: NWListener?
    private var sessions: [UUID: PeerSession] = [:]
    private var controlSessionId: UUID?
    private var framesSessionId: UUID?
    weak var delegate: WebSocketServerDelegate?

    init(port: UInt16 = 47800, tokenStore: TokenStore) {
        self.port = port
        self.tokenStore = tokenStore
    }

    func start() throws {
        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 8 * 1024 * 1024

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: port) ?? 47800
        )

        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                NSLog("[WebSocketServer] Listener failed: %@", String(describing: error))
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            for session in self.sessions.values {
                session.close(reason: "helper_quit")
            }
            self.sessions.removeAll()
            self.controlSessionId = nil
            self.framesSessionId = nil
            self.listener?.cancel()
            self.listener = nil
        }
    }

    func sendToControl(_ message: WireMessage) {
        queue.async { [weak self] in
            guard let self, let id = self.controlSessionId, let session = self.sessions[id] else { return }
            session.sendText(message)
        }
    }

    func sendToFrames(_ message: WireMessage) {
        queue.async { [weak self] in
            guard let self, let id = self.framesSessionId, let session = self.sessions[id] else { return }
            session.sendText(message)
        }
    }

    func broadcastControlAndFrames(_ message: WireMessage) {
        queue.async { [weak self] in
            guard let self else { return }
            if let cid = self.controlSessionId, let c = self.sessions[cid] {
                c.sendText(message)
            }
            if let fid = self.framesSessionId, let f = self.sessions[fid] {
                f.sendText(message)
            }
        }
    }

    func closeFramesSession(reason: String) {
        queue.async { [weak self] in
            guard let self, let fid = self.framesSessionId, let session = self.sessions[fid] else { return }
            session.sendText(WireMessage(type: .close, reason: reason))
            session.close(reason: reason)
            self.sessions.removeValue(forKey: fid)
            self.framesSessionId = nil
            self.notifyCounts()
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let session = PeerSession(connection: connection, queue: queue)
        sessions[session.id] = session

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.removeSession(id: session.id)
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveNext(on: session, connection: connection)
    }

    private func receiveNext(on session: PeerSession, connection: NWConnection) {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if error != nil {
                self.removeSession(id: session.id)
                return
            }

            if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch meta.opcode {
                case .close:
                    self.removeSession(id: session.id)
                    return
                case .text:
                    if let data = content {
                        self.handleTextData(data, on: session)
                    }
                case .binary:
                    if let data = content {
                        self.handleBinaryData(data, on: session)
                    }
                default:
                    break
                }
            }

            if self.sessions[session.id] != nil {
                self.receiveNext(on: session, connection: connection)
            }
        }
    }

    private func handleTextData(_ data: Data, on session: PeerSession) {
        guard let msg = try? WireMessage.decode(from: data) else {
            rejectUnauthorized(session: session, reason: "invalid_message")
            return
        }

        if !session.isAuthenticated {
            guard msg.type == .hello,
                  tokenStore.verify(msg.token),
                  let role = msg.role else {
                rejectUnauthorized(session: session, reason: "unauthorized")
                return
            }

            session.isAuthenticated = true
            session.role = role

            switch role {
            case .control:
                if let oldId = controlSessionId, oldId != session.id, let old = sessions.removeValue(forKey: oldId) {
                    old.close(reason: "replaced")
                }
                controlSessionId = session.id
            case .frames:
                if let oldId = framesSessionId, oldId != session.id, let old = sessions.removeValue(forKey: oldId) {
                    old.close(reason: "replaced")
                }
                framesSessionId = session.id
            }

            session.sendText(WireMessage(type: .hello, role: role))
            notifyCounts()

            let sanitized = WireMessage(
                v: msg.v,
                type: msg.type,
                role: role,
                skipSeconds: msg.skipSeconds,
                paused: msg.paused,
                currentTime: msg.currentTime,
                duration: msg.duration,
                width: msg.width,
                height: msg.height
            )
            let del = delegate
            Task {
                await del?.serverDidReceiveControlMessage(sanitized, from: role)
            }
            return
        }

        let role = session.role ?? .control
        let del = delegate
        Task {
            await del?.serverDidReceiveControlMessage(msg, from: role)
        }
    }

    private func handleBinaryData(_ data: Data, on session: PeerSession) {
        guard session.isAuthenticated, session.role == .frames else {
            rejectUnauthorized(session: session, reason: "unauthorized")
            return
        }
        guard let frame = try? BinaryFrame.decode(from: data) else { return }
        let del = delegate
        Task {
            await del?.serverDidReceiveVideoFrame(frame)
        }
    }

    private func rejectUnauthorized(session: PeerSession, reason: String) {
        session.sendText(WireMessage(type: .error, code: "unauthorized", message: reason))
        session.close(code: .privateCode(4001), reason: reason)
        sessions.removeValue(forKey: session.id)
        notifyCounts()
    }

    private func removeSession(id: UUID) {
        guard let removed = sessions.removeValue(forKey: id) else { return }
        removed.cancel()
        var framesDisconnected = false
        if controlSessionId == id {
            controlSessionId = nil
        }
        if framesSessionId == id {
            framesSessionId = nil
            framesDisconnected = true
        }
        notifyCounts()
        if framesDisconnected {
            let del = delegate
            Task {
                await del?.serverFramesSessionDidDisconnect()
            }
        }
    }

    private func notifyCounts() {
        let count = sessions.values.filter(\.isAuthenticated).count
        let hasControl = controlSessionId != nil
        let hasFrames = framesSessionId != nil
        let del = delegate
        Task {
            await del?.serverDidUpdateClientCount(count, hasControl: hasControl, hasFrames: hasFrames)
        }
    }
}
