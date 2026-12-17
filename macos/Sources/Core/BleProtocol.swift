import Foundation

enum BleProtocol {
    static let serviceUUID = "7E3A0001-9B4C-4F12-A8D5-6C1E2B3A4D00"
    static let commandUUID = "7E3A0002-9B4C-4F12-A8D5-6C1E2B3A4D00"
    static let responseUUID = "7E3A0003-9B4C-4F12-A8D5-6C1E2B3A4D00"

    enum CommandName: String, Decodable {
        case auth = "AUTH"
        case state = "STATE"
        case source = "SOURCE"
        case volume = "VOLUME"
        case mute = "MUTE"
        case backlight = "BACKLIGHT"
        case ping = "PING"
        case wake = "WAKE"
    }

    enum Command {
        case auth(String)
        case state, source(Int), volume(Int), mute, backlight(Int), ping, wake

        var name: CommandName {
            switch self {
            case .auth: return .auth
            case .state: return .state
            case .source: return .source
            case .volume: return .volume
            case .mute: return .mute
            case .backlight: return .backlight
            case .ping: return .ping
            case .wake: return .wake
            }
        }

        func encode() throws -> Data {
            let argument: String?
            switch self {
            case .auth(let token):
                guard !token.isEmpty, !token.utf8.contains(where: { $0 < 32 || $0 == 127 })
                else { throw ProtocolError.invalidCommand }
                argument = token
            case .source(let id):
                guard SourceItem.all.contains(where: { $0.id == id })
                else { throw ProtocolError.invalidCommand }
                argument = String(id)
            case .volume(let value):
                guard (0...100).contains(value) else { throw ProtocolError.invalidCommand }
                argument = String(value)
            case .backlight(let value):
                guard (1...100).contains(value) else { throw ProtocolError.invalidCommand }
                argument = String(value)
            case .state, .mute, .ping, .wake:
                argument = nil
            }
            let data = Data((name.rawValue + (argument.map { " " + $0 } ?? "") + "\n").utf8)
            guard data.count < 120 else { throw ProtocolError.invalidCommand }
            return data
        }
    }

    enum ProtocolError: Error, Equatable {
        case invalidCommand
        case lineTooLong
        case invalidResponse
    }

    struct Response: Decodable, Equatable {
        let ok: Bool
        let cmd: CommandName
        let err: String?
        let source: Int?
        let volume: Int?
        let volumeMax: Int?
        let muted: Bool?
        let backlight: Int?
        let canWake: Bool?

        static func decode(_ line: Data) throws -> Self {
            let response = try JSONDecoder().decode(Self.self, from: line)
            guard (response.ok ? response.err == nil : response.err?.isEmpty == false),
                  response.source.map({ value in SourceItem.all.contains { $0.id == value } }) ?? true,
                  response.volume.map({ (0...100).contains($0) }) ?? true,
                  response.volumeMax.map({ $0 == 100 }) ?? true,
                  response.backlight.map({ (1...100).contains($0) }) ?? true
            else { throw ProtocolError.invalidResponse }
            return response
        }
    }

    struct LineBuffer {
        private var pending = Data()

        mutating func append(_ fragment: Data) throws -> [Data] {
            var lines: [Data] = []
            for byte in fragment {
                if byte == 10 {
                    lines.append(pending)
                    pending = Data()
                } else if pending.count < 512 {
                    pending.append(byte)
                } else {
                    pending.removeAll()
                    throw ProtocolError.lineTooLong
                }
            }
            return lines
        }
    }
}
