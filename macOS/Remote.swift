import Foundation
import SystemConfiguration

struct Reply {
    let code: Int
    let mime: String
    let body: Data

    init(_ code: Int, _ message: String) {
        self.init(code, [code == 200 ? "result" : "error": message])
    }
    init(_ code: Int, _ data: [String:Any]) {
        self.init(code, "application/json", (try? JSONSerialization.data(withJSONObject: data)) ?? Data())
    }
    init(_ code: Int, _ mime: String, _ body: Data) {
        self.code = code
        self.mime = mime
        self.body = body
    }
}

// All operations, including the drag watchdog, run on the server's serial queue.
struct RemoteDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let address: String
    let lastSeen: Date
}

private struct RateLimit {
    private var times = [TimeInterval]()
    var isEmpty: Bool { times.isEmpty }
    mutating func count(at now: TimeInterval, window: TimeInterval) -> Int {
        times.removeAll { now - $0 >= window }
        return times.count
    }
    mutating func add(_ now: TimeInterval) { times.append(now) }
}

final class Remote {
    private struct Session {
        let id = UUID()
        let name: String
        let address: String
        var lastSeen = Date()
        let start = ProcessInfo.processInfo.systemUptime
        var recent = [String]()
        var requests = RateLimit()
    }
    private struct Job {
        let token: String
        let id: String?
        let args: [String]
        let reply: (Reply) -> Void
    }
    private var sessions = [String:Session]()
    // One device must not exhaust the limits of another.
    private var failures = [String:RateLimit]()
    private var strangers = [String:RateLimit]()
    private var allFailures = RateLimit()
    private var waiting = [Job]()
    private let player: InputPlayer
    private var dragOwner: String?
    private var dragLimit: TimeInterval = 0
    private var pin: String
    private let files: [String:Reply]
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(pin: String, assets: URL, queue: DispatchQueue, simulate: Bool = false) throws {
        self.pin = pin
        player = InputPlayer(queue:queue,simulate:simulate)
        var files = [String:Reply]()
        let resources = ["index.html":"text/html; charset=utf-8", "remote.css":"text/css; charset=utf-8",
                         "remote.js":"text/javascript; charset=utf-8",
                         "app.webmanifest":"application/manifest+json", "penguin.svg":"image/svg+xml",
                         "favicon.ico":"image/x-icon",
                         "favicon-16.png":"image/png",
                         "favicon-32.png":"image/png",
                         "favicon-48.png":"image/png",
                         "favicon-192.png":"image/png", "icon.png":"image/png", "touch-152.png":"image/png", "touch-167.png":"image/png",
                         "apple-touch-icon.png":"image/png"]
        for (file, type) in resources {
            let directory = type.hasPrefix("image/") ? assets.appendingPathComponent("assets") : assets
            let body = try Data(contentsOf: directory.appendingPathComponent(file))
            files[file == "index.html" ? "/" : "/" + file] = Reply(200,type,body)
        }
        // Browsers also request icons from the site root.
        for (path, reply) in files where reply.mime.hasPrefix("image/") {
            files["/assets" + path] = reply
        }
        files["/apple-touch-icon-precomposed.png"] = files["/apple-touch-icon.png"]
        for size in [152, 167, 180] {
            let icon = files[size == 180 ? "/apple-touch-icon.png" : "/touch-\(size).png"]
            files["/apple-touch-icon-\(size)x\(size).png"] = icon
            files["/apple-touch-icon-\(size)x\(size)-precomposed.png"] = icon
        }
        self.files = files
    }

    var hasSessions: Bool { !sessions.isEmpty }

    var devices: [RemoteDevice] {
        sessions.values.sorted { $0.start < $1.start }.map {
            RemoteDevice(id:$0.id,name:$0.name,address:$0.address,lastSeen:$0.lastSeen)
        }
    }

    func disconnect(_ id: UUID) {
        guard let token = sessions.first(where: { $0.value.id == id })?.key else { return }
        if dragOwner == token { release() }
        sessions.removeValue(forKey:token)
    }

    func reset(pin: String) {
        player.finish()
        waiting.removeAll()
        release()
        sessions.removeAll()
        failures.removeAll()
        strangers.removeAll()
        allFailures = RateLimit()
        self.pin = pin
    }

    private func release() {
        guard dragOwner != nil else { return }
        if player.allowed, let end = try? player.sequence(["dragEnd"]) { player.play(end) {} }
        dragOwner = nil
    }

    func tick() {
        if dragOwner != nil && now >= dragLimit { release() }
    }

    private func arguments(_ d: [String:Any]) -> [String]? {
        guard let cmd = d["cmd"] as? String else { return nil }
        func integer(_ name: String, _ range: ClosedRange<Int>) -> String? {
            guard let n = d[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let v = Int(n.stringValue), range.contains(v) else { return nil }
            return String(v)
        }
        switch cmd {
        case "move", "drag", "scroll":
            guard d.count == 4, let x = integer("x",-150...150), let y = integer("y",-150...150) else { return nil }
            return [cmd,x,y]
        case "text", "key":
            guard let id = d["id"] as? String, id.utf8.count == 24,
                  id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            if cmd == "key" {
                guard d.count == 5, let key = d["key"] as? String, MacInput.keyboardCodes[key] != nil,
                      let mods = integer("mods",0...31) else { return nil }
                return [cmd,key,mods]
            }
            guard d.count == 4, let text = d["text"] as? String, (1...256).contains(text.utf16.count) else { return nil }
            return [cmd,Data(text.utf8).base64EncodedString()]
        case "play","back","forward","up","down","mute","full","esc","click","right","secondClick",
             "dragStart","dragEnd","zoomIn","zoomOut","spaceLeft","spaceRight","mission","windows":
            return d.count == 2 ? [cmd] : nil
        default: return nil
        }
    }

    private var name: String { SCDynamicStoreCopyComputerName(nil,nil) as String? ?? "Mac" }

    func file(_ path: String) -> Reply {
        if path == "/pairing" { return Reply(200,["pinRequired": !pin.isEmpty]) }
        return files[path] ?? Reply(404,"Нет такой страницы")
    }

    private func stranger(_ address: String, _ time: TimeInterval) -> Bool {
        strangers = strangers.filter { var limit = $0.value; return limit.count(at:time,window:1) > 0 }
        guard strangers[address,default:RateLimit()].count(at:time,window:1) < 30 else { return false }
        strangers[address,default:RateLimit()].add(time)
        return true
    }

    private func login(_ d: [String:Any], device: String, address: String, time: TimeInterval) -> Reply {
        failures = failures.filter { var limit = $0.value; return limit.count(at:time,window:60) > 0 }
        // The total bounds guessing from several addresses at once.
        guard failures[address,default:RateLimit()].count(at:time,window:60) < 6,
              allFailures.count(at:time,window:60) < 30 else {
            return Reply(429,"Подождите минуту перед следующей попыткой")
        }
        guard d.count == 1, let entered = d["pin"] as? String else { return Reply(400,"Проверьте данные запроса") }
        guard pin.isEmpty || entered == pin else {
            failures[address,default:RateLimit()].add(time)
            allFailures.add(time)
            return Reply(403,"Неверный PIN")
        }
        if sessions.count >= 8, let first = sessions.min(by: { $0.value.start < $1.value.start })?.key {
            if dragOwner == first { release() }
            sessions.removeValue(forKey: first)
        }
        let token = UUID().uuidString + UUID().uuidString
        sessions[token] = Session(name:device,address:address)
        return Reply(200,["token":token,"computerName":name])
    }

    // The reply arrives once the command has been posted, possibly after earlier key sequences.
    func handle(_ path: String, _ body: Data, device: String = "Browser", address: String, reply: @escaping (Reply) -> Void) {
        let time = now
        let d = (try? JSONSerialization.jsonObject(with: body)) as? [String:Any]
        let token = d?["token"] as? String ?? ""
        guard path != "/login", sessions[token] != nil else {
            guard stranger(address,time) else { return reply(Reply(429,"Слишком много запросов")) }
            guard let d else { return reply(Reply(400,"Проверьте данные запроса")) }
            return reply(path == "/login" ? login(d,device:device,address:address,time:time)
                                          : Reply(403,"Подключитесь заново"))
        }
        guard let d, sessions[token]!.requests.count(at:time,window:1) < 90 else {
            return reply(Reply(429,"Слишком много запросов"))
        }
        sessions[token]!.requests.add(time)
        sessions[token]!.lastSeen = Date()
        if path == "/logout" && d.count == 1 {
            if dragOwner == token { release() }
            sessions.removeValue(forKey:token)
            return reply(Reply(200,"OK"))
        }
        // An open WebSocket checks its session in place, which also keeps the socket alive.
        if path == "/session" && d.count == 1 || path == "/command" && d.count == 2 && d["cmd"] as? String == "session" {
            return reply(Reply(200,["computerName":name]))
        }
        guard path == "/command", let args = arguments(d) else { return reply(Reply(400,"Проверьте данные запроса")) }
        let job = Job(token:token,id:d["id"] as? String,args:args,reply:reply)
        // Pointer movement is safe during a key sequence. Clicks and scrolling would pick up its modifiers.
        if player.busy && args[0] != "move" { waiting.append(job) } else { perform(job) }
    }

    private func perform(_ job: Job) {
        let token = job.token, cmd = job.args[0]
        guard sessions[token] != nil else { return job.reply(Reply(403,"Подключитесь заново")) }
        tick()
        if let owner = dragOwner, owner != token { return job.reply(Reply(409,"Пульт занят")) }
        if cmd == "drag" || cmd == "dragEnd" {
            guard dragOwner != nil else { return job.reply(Reply(409,"Перетаскивание завершено")) }
        } else { release() }
        if let id = job.id {
            guard !sessions[token]!.recent.contains(id) else { return job.reply(Reply(409,"Повторная отправка отменена")) }
            sessions[token]!.recent.append(id)
            if sessions[token]!.recent.count > 256 { sessions[token]!.recent.removeFirst() }
        }
        guard player.allowed else {
            release()
            return job.reply(Reply(503,"Разрешите PengRemote управление в настройках универсального доступа Mac."))
        }
        if cmd == "dragStart" || cmd == "drag" {
            dragOwner = token
            dragLimit = now + 0.9
        } else { dragOwner = nil }
        if cmd == "move" || cmd == "drag", let x = Int(job.args[1]), let y = Int(job.args[2]) {
            player.glide(cmd == "drag" ? .leftMouseDragged : .mouseMoved,x:x,y:y)
            return job.reply(Reply(200,"OK"))
        }
        guard let sequence = try? player.sequence(job.args) else {
            release()
            return job.reply(Reply(400,"Проверьте данные запроса"))
        }
        player.play(sequence) { [weak self] in
            job.reply(Reply(200,"OK"))
            self?.performWaiting()
        }
    }

    private func performWaiting() {
        while !player.busy && !waiting.isEmpty { perform(waiting.removeFirst()) }
    }
}
