import Foundation

public enum WireMessageType: String, Codable, Sendable {
    case hello
    case state
    case play
    case pause
    case seek
    case close
    case hotkey
    case error
}

public enum ClientRole: String, Codable, Sendable {
    case control
    case frames
}

public enum HotkeyAction: String, Codable, Sendable {
    case toggle
    case playPause = "play_pause"
    case seekBack = "seek_back"
    case seekForward = "seek_forward"
}

public struct WireMessage: Codable, Sendable, Equatable {
    public let v: Int
    public let type: WireMessageType
    public var token: String?
    public var role: ClientRole?
    public var skipSeconds: Int?
    public var paused: Bool?
    public var currentTime: Double?
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var pipActive: Bool?
    public var keepAlive: Bool?
    public var delta: Double?
    public var action: HotkeyAction?
    public var reason: String?
    public var code: String?
    public var message: String?

    public init(
        v: Int = 1,
        type: WireMessageType,
        token: String? = nil,
        role: ClientRole? = nil,
        skipSeconds: Int? = nil,
        paused: Bool? = nil,
        currentTime: Double? = nil,
        duration: Double? = nil,
        width: Int? = nil,
        height: Int? = nil,
        pipActive: Bool? = nil,
        keepAlive: Bool? = nil,
        delta: Double? = nil,
        action: HotkeyAction? = nil,
        reason: String? = nil,
        code: String? = nil,
        message: String? = nil
    ) {
        self.v = v
        self.type = type
        self.token = token
        self.role = role
        self.skipSeconds = skipSeconds
        self.paused = paused
        self.currentTime = currentTime
        self.duration = duration
        self.width = width
        self.height = height
        self.pipActive = pipActive
        self.keepAlive = keepAlive
        self.delta = delta
        self.action = action
        self.reason = reason
        self.code = code
        self.message = message
    }

    public static func decode(from data: Data) throws -> WireMessage {
        let msg = try JSONDecoder().decode(WireMessage.self, from: data)
        guard msg.v == 1 else {
            throw ProtocolError.unsupportedVersion(msg.v)
        }
        return msg
    }

    public func encode() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

public enum ProtocolError: Error, Sendable, Equatable {
    case unsupportedVersion(Int)
    case binaryTooShort(Int)
    case unknownBinaryKind(UInt8)
}

public struct BinaryFrame: Sendable, Equatable {
    public static let jpegKind: UInt8 = 0x01
    public static let headerSize = 5

    public let kind: UInt8
    public let frameId: UInt32
    public let payload: Data

    public init(kind: UInt8 = BinaryFrame.jpegKind, frameId: UInt32, payload: Data) {
        self.kind = kind
        self.frameId = frameId
        self.payload = payload
    }

    public static func decode(from data: Data) throws -> BinaryFrame {
        guard data.count >= headerSize else {
            throw ProtocolError.binaryTooShort(data.count)
        }
        let kind = data[data.startIndex]
        guard kind == jpegKind else {
            throw ProtocolError.unknownBinaryKind(kind)
        }
        let b1 = UInt32(data[data.startIndex + 1]) << 24
        let b2 = UInt32(data[data.startIndex + 2]) << 16
        let b3 = UInt32(data[data.startIndex + 3]) << 8
        let b4 = UInt32(data[data.startIndex + 4])
        let frameId = b1 | b2 | b3 | b4
        let payload = data.subdata(in: (data.startIndex + headerSize)..<data.endIndex)
        return BinaryFrame(kind: kind, frameId: frameId, payload: payload)
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.headerSize + payload.count)
        out.append(kind)
        var be = frameId.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}
