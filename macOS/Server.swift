import Foundation
import Network

struct LAN: Hashable {
    let device: String
    let ip: String
    let mask: UInt32

    func contains(_ address: IPv4Address) -> Bool {
        guard let local = IPv4Address(ip) else { return false }
        let bits = address.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let ours = local.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return bits & mask == ours & mask
    }

    static func available() -> [LAN] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var result = [LAN]()
        for p in sequence(first:head,next:{$0.pointee.ifa_next}) {
            let item = p.pointee
            guard let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
                  let net = item.ifa_netmask, item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            let device = String(cString:item.ifa_name)
            guard device.hasPrefix("en") else { continue }
            var ip = UnsafeRawPointer(addr).assumingMemoryBound(to:sockaddr_in.self).pointee.sin_addr
            let prefix = UInt32(bigEndian:ip.s_addr)
            guard prefix >> 24 == 10 || prefix >> 20 == 0xac1 || prefix >> 16 == 0xc0a8 else { continue }
            let mask = UnsafeRawPointer(net).assumingMemoryBound(to:sockaddr_in.self).pointee.sin_addr.s_addr
            var buffer = [CChar](repeating:0,count:Int(INET_ADDRSTRLEN))
            guard mask != 0, inet_ntop(AF_INET,&ip,&buffer,socklen_t(buffer.count)) != nil else { continue }
            result.append(LAN(device:device,ip:String(cString:buffer),mask:mask))
        }
        return result.sorted { $0.device < $1.device }
    }
}

private final class Client {
    let connection: NWConnection
    let address: IPv4Address
    var active = false
    var lastActive = ProcessInfo.processInfo.systemUptime
    var buffer = Data()
    var socket: WebSocket?
    var authority = ""
    var deadline = ProcessInfo.processInfo.systemUptime + 5
    init(_ connection: NWConnection, _ address: IPv4Address) {
        self.connection = connection
        self.address = address
    }
}

final class Server {
    private let queue = DispatchQueue(label:"PengRemote.input",qos:.userInteractive)
    private let listener: NWListener
    private let remote: Remote
    private let lan: LAN
    private var clients = [ObjectIdentifier:Client]()
    private var timer: DispatchSourceTimer?
    private var running = false
    private var activity: NSObjectProtocol?
    private func updateActivity() {
        if remote.hasSessions && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
                                                             reason:"PengRemote interactive input")
        } else if !remote.hasSessions, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
    private var host = ""
    private var alias: String?

    func setBonjourName(_ name: String?) {
        queue.sync {
            guard running, let port = listener.port else { return }
            alias = name.map { "\($0):\(port.rawValue)" }
        }
    }

    static func accepts(host: String?, ip: String, alias: String?, origin: String?, post: Bool) -> Bool {
        guard let host, !host.isEmpty, host == ip || host == alias else { return false }
        return !post || origin == "http://" + host
    }

    var state: ((Result<String,Error>) -> Void)?

    init(lan: LAN, pin: String, trusted: [TrustedDevice] = [], assets: URL, port: UInt16 = 8765, simulate: Bool = false) throws {
        self.lan = lan
        remote = try Remote(pin:pin,trusted:trusted,assets:assets,queue:queue,simulate:simulate)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let config = NWParameters(tls:nil,tcp:tcp)
        config.allowLocalEndpointReuse = true
        config.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(lan.ip),port:NWEndpoint.Port(rawValue:port)!)
        listener = try NWListener(using:config)
    }

    func start() {
        queue.async { [self] in
            running = true
            listener.stateUpdateHandler = { [weak self] value in
                guard let self, self.running else { return }
                switch value {
                case .ready:
                    guard let port = self.listener.port else { return }
                    self.host = "\(self.lan.ip):\(port.rawValue)"
                    self.state?(.success(self.host))
                case .failed(let error), .waiting(let error):
                    self.shutdown()
                    self.state?(.failure(error))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.running, !self.host.isEmpty,
                      case .hostPort(.ipv4(let ip),_) = connection.endpoint, self.lan.contains(ip), self.makeRoom(for:ip) else {
                    connection.cancel()
                    return
                }
                let client = Client(connection,ip)
                self.clients[ObjectIdentifier(client)] = client
                connection.start(queue:self.queue)
                self.receive(client)
            }
            let clock = DispatchSource.makeTimerSource(queue:queue)
            clock.schedule(deadline:.now(),repeating:.milliseconds(100))
            clock.setEventHandler { [weak self] in
                guard let self else { return }
                self.remote.tick()
                self.updateActivity()
                for client in self.clients.values where client.deadline < ProcessInfo.processInfo.systemUptime {
                    self.close(client)
                }
            }
            timer = clock
            clock.resume()
            listener.start(queue:queue)
        }
    }

    var devices: [RemoteDevice] { queue.sync { remote.devices } }
    func disconnect(_ id: UUID) { queue.sync { remote.disconnect(id) } }
    func onFieldLength(_ handler: @escaping () -> Int?) { queue.sync { remote.fieldLength = handler } }
    func onVolume(_ adjustable: @escaping (String) -> Bool) { queue.sync { remote.volumeAdjustable = adjustable } }
    func setVolumeArrows(_ on: Bool) { queue.sync { remote.volumeArrows = on } }
    func forget(_ device: String) { queue.sync { remote.forget(device) } }
    /// Called on the server's queue.
    func onTrustedChange(_ handler: @escaping ([TrustedDevice]) -> Void) { queue.sync { remote.trustedChanged = handler } }

    func reset(pin: String) {
        queue.sync {
            for client in clients.values { close(client) }
            remote.reset(pin:pin)
        }
    }

    func stop() { queue.sync { shutdown() } }
    private func shutdown() {
        running = false
        alias = nil
        timer?.cancel()
        timer = nil
        listener.cancel()
        for client in clients.values { close(client) }
        remote.reset(pin:"")
        updateActivity()
    }
    // A browser keeps several idle connections open. Replace the oldest one instead of refusing a new page.
    private func makeRoom(for address: IPv4Address) -> Bool {
        let own = clients.values.filter { $0.address == address }
        let crowd = own.count >= 12 ? own : clients.count >= 64 ? Array(clients.values) : []
        guard !crowd.isEmpty else { return true }
        guard let idle = crowd.filter({ $0.socket == nil && !$0.active }).min(by:{ $0.lastActive < $1.lastActive }) else { return false }
        close(idle)
        return true
    }

    private func close(_ client: Client) {
        clients.removeValue(forKey:ObjectIdentifier(client))
        client.connection.cancel()
    }

    private func receive(_ client: Client) {
        client.connection.receive(minimumIncompleteLength:1, maximumLength:16384) { [weak self,weak client] data,_,done,error in
            guard let self, let client, self.running, self.clients[ObjectIdentifier(client)] != nil else { return }
            guard error == nil, let data, !data.isEmpty else { self.close(client); return }
            if client.buffer.isEmpty && client.socket == nil { client.deadline = ProcessInfo.processInfo.systemUptime + 5 }
            client.lastActive = ProcessInfo.processInfo.systemUptime
            client.buffer.append(data)
            if client.socket != nil {
                self.readSocket(client)
                return
            }
            // A TLS handshake cannot contain an HTTP request on this plaintext listener.
            // Close immediately instead of waiting for the HTTP header timeout.
            if client.buffer.starts(with: [0x16, 0x03]) {
                self.close(client)
                return
            }
            guard client.buffer.count <= 16384 else { self.close(client); return }
            do {
                switch try self.parse(client.buffer, client) {
                case .partial:
                    if done { self.close(client) } else { self.receive(client) }
                case .upgrade(let handshake):
                    client.buffer.removeAll()
                    client.socket = WebSocket()
                    self.writeSocket(handshake,client)
                case .reply(let reply):
                    self.send(reply,to:client,finish:done || reply.code >= 400)
                case .post(let path, let body, let device):
                    client.active = true
                    self.remote.handle(path,body,device:device,address:client.address.debugDescription,host:client.authority) { [weak self,weak client] reply in
                        guard let self, let client else { return }
                        self.send(reply,to:client,finish:done || reply.code >= 400)
                    }
                }
            } catch { self.send(Reply(400,"Некорректный запрос"),to:client,finish:true) }
        }
    }

    private func readSocket(_ client: Client) {
        guard running, clients[ObjectIdentifier(client)] != nil else { return }
        guard client.authority == host || client.authority == alias else { close(client); return }
        do {
            guard let message = try client.socket?.next(&client.buffer) else { receive(client); return }
            switch message {
            case .close: writeSocket(WebSocket.frame(Data(),opcode:8),client,finish:true)
            case .ping(let data): writeSocket(WebSocket.frame(data,opcode:10),client)
            case .text(let body):
                remote.handle("/command",body,address:client.address.debugDescription) { [weak self,weak client] reply in
                    guard let self, let client else { return }
                    let envelope = Data("[\(reply.code),".utf8) + reply.body + Data("]".utf8)
                    self.writeSocket(WebSocket.frame(envelope),client,finish:reply.code == 403 || reply.code == 429)
                }
            }
        } catch { close(client) }
    }

    private func writeSocket(_ data: Data, _ client: Client, finish: Bool = false) {
        client.connection.send(content:data,completion:.contentProcessed { [weak self,weak client] error in
            guard let self, let client else { return }
            if finish || error != nil { self.close(client); return }
            client.deadline = ProcessInfo.processInfo.systemUptime + 60
            self.readSocket(client)
        })
    }

    // One bounded HTTP/1.1 request at a time. No chunked transfers or pipelining.
    private enum Invalid: Error { case request }
    private enum Request { case partial, upgrade(Data), reply(Reply), post(String,Data,String) }
    private func parse(_ data: Data, _ client: Client) throws -> Request {
        guard let marker = data.range(of:Data("\r\n\r\n".utf8)) else {
            if data.count > 12288 { throw Invalid.request }
            return .partial
        }
        guard marker.lowerBound <= 12288,
              let head = String(data:data[..<marker.lowerBound],encoding:.utf8) else { throw Invalid.request }
        let lines = head.components(separatedBy:"\r\n")
        let first = lines[0].split(separator:" ")
        guard first.count == 3, first[2] == "HTTP/1.1" else { throw Invalid.request }
        var headers = [String:String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of:":") else { throw Invalid.request }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, !name.contains(where:{$0.isWhitespace}), headers[name] == nil else { throw Invalid.request }
            headers[name] = line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
        }
        guard Self.accepts(host:headers["host"]?.lowercased(),ip:host,alias:alias,
                           origin:headers["origin"],post:first[0] == "POST"),
              headers["transfer-encoding"] == nil else { return .reply(Reply(403,"Неверный адрес")) }
        client.authority = headers["host"]?.lowercased() ?? ""
        let path = String(first[1])
        let body = data[marker.upperBound...]
        if first[0] == "GET" || first[0] == "HEAD" {
            guard body.isEmpty, headers["content-length"] == nil || headers["content-length"] == "0" else { throw Invalid.request }
            if path == "/ws" {
                guard first[0] == "GET", headers["origin"] == "http://" + client.authority,
                      let handshake = WebSocket.handshake(headers) else { return .reply(Reply(403,"Недопустимый источник")) }
                return .upgrade(handshake)
            }
            return .reply(remote.file(path))
        }
        guard first[0] == "POST",
              headers["content-type"]?.lowercased().split(separator:";").first == "application/json" else {
            return .reply(Reply(403,"Недопустимый источник"))
        }
        guard let raw = headers["content-length"], raw.allSatisfy({$0.isNumber}),
              let length = Int(raw), (1...4095).contains(length), body.count <= length else { throw Invalid.request }
        if body.count < length { return .partial }
        let agent = headers["user-agent"] ?? ""
        let device: String
        if headers["x-peng-device"] == "iPad" || agent.contains("iPad") { device = "iPad" }
        else if agent.contains("iPhone") { device = "iPhone" }
        else if agent.contains("Macintosh") { device = "Mac" }
        else if agent.contains("Android") { device = "Android" }
        else { device = "Браузер" }
        return .post(path,Data(body),device)
    }

    private func send(_ reply: Reply, to client: Client, finish: Bool) {
        let socketSource = client.authority.isEmpty ? "" : "ws://" + client.authority
        let cache = reply.mime.hasPrefix("image/") ? "private, max-age=86400" : "no-store"
        let headers = ["HTTP/1.1 \(reply.code) \(reply.code == 200 ? "OK" : "Error")",
                       "Content-Type: \(reply.mime)", "Content-Length: \(reply.body.count)",
                       "Cache-Control: " + cache, "X-Frame-Options: DENY", "X-Content-Type-Options: nosniff",
                       "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self' \(socketSource); manifest-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
                       "Referrer-Policy: no-referrer", "Connection: \(finish ? "close" : "keep-alive")","",""]
        let headersOnly = client.buffer.starts(with: "HEAD ".utf8)
        client.buffer.removeAll(keepingCapacity:true)
        let response = Data(headers.joined(separator:"\r\n").utf8) + (headersOnly ? Data() : reply.body)
        client.connection.send(content:response,completion:.contentProcessed { [weak self,weak client] error in
            guard let self, let client, self.running else { return }
            if finish || error != nil { self.close(client); return }
            client.active = false
            client.deadline = ProcessInfo.processInfo.systemUptime + 45
            self.receive(client)
        })
    }
}
