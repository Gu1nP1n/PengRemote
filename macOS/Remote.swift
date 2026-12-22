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

final class Remote {
    private struct Session {
        let id = UUID()
        let name: String
        let address: String
        var lastSeen = Date()
        let start = ProcessInfo.processInfo.systemUptime
        var recent = [String]()
    }
    private var sessions = [String:Session]()
    private var failures = [TimeInterval]()
    private var requests = [TimeInterval]()
    private var dragOwner: String?
    private var dragLimit: TimeInterval = 0
    private var pin: String
    private let simulate: Bool
    private let files: [String:Reply]
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(pin: String, assets: URL, simulate: Bool = false) throws {
        self.pin = pin
        self.simulate = simulate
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
        // Preserve the default browser paths alongside versioned image URLs.
        for (path, reply) in files where reply.mime.hasPrefix("image/") {
            files["/assets" + path] = reply
            files["/icons/v2" + path] = reply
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
        release()
        sessions.removeAll()
        failures.removeAll()
        requests.removeAll()
        self.pin = pin
    }

    private func release() {
        guard dragOwner != nil else { return }
        _ = try? execute(["dragEnd"], simulate: simulate)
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

    func handle(_ path: String, _ body: Data?, device: String = "Browser", address: String = "") -> Reply {
        guard let body else {
            if path == "/pairing" { return Reply(200,["pinRequired": !pin.isEmpty]) }
            return files[path] ?? Reply(404,"Нет такой страницы")
        }
        let time = now
        requests.removeAll { time - $0 >= 1 }
        guard requests.count < 90 else { return Reply(429,"Слишком много запросов") }
        requests.append(time)
        let bad = Reply(400,"Проверьте данные запроса")
        guard let d = try? JSONSerialization.jsonObject(with: body) as? [String:Any] else { return bad }
        if path == "/login" {
            failures.removeAll { time - $0 >= 60 }
            guard failures.count < 6 else { return Reply(429,"Подождите минуту перед следующей попыткой") }
            guard d.count == 1, let entered = d["pin"] as? String else { return bad }
            guard pin.isEmpty || entered == pin else {
                failures.append(time)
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
        guard let token = d["token"] as? String, var session = sessions[token] else {
            return Reply(403,"Подключитесь заново")
        }
        session.lastSeen = Date()
        sessions[token] = session
        if path == "/session" || path == "/logout" {
            guard d.count == 1 else { return bad }
            if path == "/session" { return Reply(200,["computerName":name]) }
            if dragOwner == token { release() }
            sessions.removeValue(forKey:token)
            return Reply(200,"OK")
        }
        guard path == "/command", let args = arguments(d) else { return bad }
        tick()
        if let owner = dragOwner, owner != token { return Reply(409,"Пульт занят") }
        let cmd = args[0]
        if cmd == "drag" || cmd == "dragEnd" {
            guard dragOwner != nil else { return Reply(409,"Перетаскивание завершено") }
        } else { release() }
        if let id = d["id"] as? String {
            guard !session.recent.contains(id) else { return Reply(409,"Повторная отправка отменена") }
            session.recent.append(id)
            if session.recent.count > 256 { session.recent.removeFirst() }
            sessions[token] = session
        }
        do {
            guard try execute(args, simulate: simulate) == 0 else {
                release()
                return Reply(503,"Разрешите PengRemote управление в настройках универсального доступа Mac.")
            }
        } catch { release(); return bad }
        if cmd == "dragStart" || cmd == "drag" {
            dragOwner = token
            dragLimit = now + 0.9
        } else { dragOwner = nil }
        return Reply(200,"OK")
    }
}
