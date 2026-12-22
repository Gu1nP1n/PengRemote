import Foundation
import CryptoKit

// RFC 6455, text messages only. The HTTP listener owns all I/O and backpressure.
struct WebSocket {
    enum Invalid: Error { case frame }
    private var fragments: Data?

    static func handshake(_ headers: [String:String]) -> Data? {
        guard headers["upgrade"]?.lowercased() == "websocket",
              headers["connection"]?.lowercased().split(separator:",").contains(where:{
                  $0.trimmingCharacters(in:.whitespaces) == "upgrade"
              }) == true, headers["sec-websocket-version"] == "13",
              let key = headers["sec-websocket-key"], Data(base64Encoded:key)?.count == 16 else { return nil }
        // SHA-1 is required by the WebSocket handshake. Authentication stays in Remote.
        let challenge = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        let accept = Data(Insecure.SHA1.hash(data:challenge)).base64EncodedString()
        return Data(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n" +
                     "Connection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n").utf8)
    }

    enum Message { case text(Data), ping(Data), close }
    mutating func next(_ buffer: inout Data) throws -> Message? {
        while buffer.count >= 2 {
            let i = buffer.startIndex
            let a = buffer[i], b = buffer[i+1], op = a & 15
            let final = a & 128 != 0
            guard a & 112 == 0, b & 128 != 0 else { throw Invalid.frame }
            var length = Int(b & 127), offset = i + 2
            guard length != 127, op < 8 || (final && length <= 125) else { throw Invalid.frame }
            if length == 126 {
                guard buffer.count >= 4 else { return nil }
                length = Int(buffer[offset]) * 256 + Int(buffer[offset+1])
                guard length >= 126 else { throw Invalid.frame }
                offset += 2
            }
            guard length <= 4095 else { throw Invalid.frame }
            let start = offset + 4
            guard buffer.endIndex >= start + length else { return nil }
            var payload = Data(capacity:length)
            for n in 0..<length { payload.append(buffer[start+n] ^ buffer[offset+n%4]) }
            buffer.removeFirst(start + length - i)
            switch op {
            case 8: return .close
            case 9: return .ping(payload)
            case 10: continue
            case 1 where fragments == nil: fragments = payload
            case 0 where fragments != nil:
                guard fragments!.count + length <= 4095 else { throw Invalid.frame }
                fragments!.append(payload)
            default: throw Invalid.frame
            }
            if final {
                guard let text = fragments, String(data:text,encoding:.utf8) != nil else { throw Invalid.frame }
                fragments = nil
                return .text(text)
            }
        }
        return nil
    }

    static func frame(_ body: Data, opcode: UInt8 = 1) -> Data {
        var data = Data([128 | opcode])
        if body.count < 126 { data.append(UInt8(body.count)) }
        else { data.append(contentsOf:[126,UInt8(body.count >> 8),UInt8(body.count & 255)]) }
        data.append(body)
        return data
    }
}
