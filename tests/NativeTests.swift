import AppKit
import Carbon.HIToolbox
import CryptoKit
import Network

@main
struct NativeTests {
    static func checkInput() throws {
        for (name, code) in ["back":123, "forward":124, "full":3, "esc":53] {
            let pair = try MacInput.events([name])
            precondition(pair.map(\.type) == [.keyDown, .keyUp])
            precondition(pair.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == code })
        }
        for (name, code) in ["play":16, "up":0, "down":1, "mute":7] {
            let pair = try MacInput.events([name])
            precondition(pair.count == 2)
            for (event, flags) in zip(pair, [0xa00, 0xb00]) {
                let native = NSEvent(cgEvent: event)!
                precondition(native.type == .systemDefined && native.subtype.rawValue == 8)
                precondition(native.data1 == (code << 16 | flags))
            }
        }
        let click = try MacInput.events(["click"])
        let move = try MacInput.events(["move","1","-1"])
        precondition(click.map(\.type) == [.leftMouseDown,.leftMouseUp] && move.first?.type == .mouseMoved)
        let right = try MacInput.events(["right"])
        let second = try MacInput.events(["secondClick"])
        let scroll = try MacInput.events(["scroll","8","-4"])
        let drag = try MacInput.events(["drag","5","-3"])
        precondition(right.map(\.type) == [.rightMouseDown, .rightMouseUp])
        precondition(second.allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == 2 })
        precondition(scroll.first?.type == .scrollWheel && drag.first?.type == .leftMouseDragged)
        let main = CGRect(x: 0,y: 0,width: 1440,height: 900)
        let left = CGRect(x: -1600,y: 0,width: 1600,height: 1000)
        let origin = CGPoint(x: 10, y: 895)
        precondition(MacInput.target(from: origin, to: CGPoint(x: 10,y: 945), screens: [main,left]).y == 899)
        precondition(MacInput.target(from: origin, to: CGPoint(x: -20,y: 899), screens: [main,left]).x == -20)
        precondition(move[0].getIntegerValueField(.mouseEventDeltaY) == -1)
        for (name, code) in ["mission":126,"windows":125,"spaceLeft":123,"spaceRight":124] {
            let chord = try MacInput.events([name])
            precondition(chord.count == 4 && chord[0].flags == .maskControl && chord[3].flags.isEmpty)
            precondition(chord[1].type == .keyDown && chord[2].type == .keyUp)
            for key in chord[1...2] {
                precondition(key.getIntegerValueField(.keyboardEventKeycode) == code)
                precondition(key.flags == [.maskControl, .maskSecondaryFn, .maskNumericPad])
            }
        }
        for name in ["zoomIn","zoomOut"] {
            let pair = try MacInput.events([name])
            precondition(pair.allSatisfy { $0.flags.contains(name.hasPrefix("zoom") ? .maskCommand : .maskControl) })
        }
        let sample = "Тест Hello 123! 🙂"
        let letters = try MacInput.events(["text", Data(sample.utf8).base64EncodedString()])
        precondition(letters.count == sample.count * 2)
        var restored = [UInt16]()
        for i in stride(from: 0, to: letters.count, by: 2) {
            var units = [UInt16](repeating: 0, count: 20), length = 0
            letters[i].keyboardGetUnicodeString(maxStringLength: 20, actualStringLength: &length, unicodeString: &units)
            restored.append(contentsOf: units.prefix(length))
        }
        precondition(String(decoding: restored, as: UTF16.self) == sample)
        for (name, code) in MacInput.keyboardCodes {
            for bits in 0...31 {
                let chord = try MacInput.events(["key", name, String(bits)])
                let n = bits.nonzeroBitCount
                precondition(chord.count == 2 + n * 2)
                precondition(chord[n].type == .keyDown && chord[n + 1].type == .keyUp)
                let expected = bits & 16 == 0 ? code : (["left":115,"right":119,"up":116,"down":121,"backspace":117][name] ?? code)
                precondition(chord[n].getIntegerValueField(.keyboardEventKeycode) == expected)
                if bits & 16 != 0 {
                    precondition(chord[0].getIntegerValueField(.keyboardEventKeycode) == kVK_Function)
                    precondition(chord[n].flags.contains(.maskSecondaryFn))
                }
                if n > 0 {
                    precondition(chord.last?.flags.isEmpty == true)
                    for i in 0..<n {
                        let first = chord[i], last = chord[chord.count - i - 1]
                        precondition(first.type == .flagsChanged && last.type == .flagsChanged)
                        precondition(first.getIntegerValueField(.keyboardEventKeycode) == last.getIntegerValueField(.keyboardEventKeycode))
                    }
                }
            }
        }
        let rightArrow = try MacInput.events(["key","right","2"])
        precondition(rightArrow[1].flags == [.maskControl,.maskSecondaryFn,.maskNumericPad])
        // HDMI: the arrows and M replace the volume keys.
        for (command, replaced) in ["up":["key","up","0"],"down":["key","down","0"],"mute":["key","m","0"],"play":["play"]] {
            precondition(Volume.arguments([command],arrows:true,adjustable:{ _ in true }) == [command])
            precondition(Volume.arguments([command],arrows:true,adjustable:{ _ in false }) == replaced)
            precondition(Volume.arguments([command],arrows:false,adjustable:{ _ in false }) == (command == "play" ? ["play"] : nil))
        }
        let copy = try MacInput.events(["key","c","8"])
        precondition(copy[1].flags == .maskCommand)
        print("Input checks passed, no events posted")
    }

    // An interrupted chord must release every key, and interrupted text must end on a key up.
    static func checkInterruption() throws {
        for (args, minimum) in [(["key","z","9"],6), (["text",Data("abcdef".utf8).base64EncodedString()],2)] {
            let queue = DispatchQueue(label:"test.input")
            let player = InputPlayer(queue:queue,simulate:true)
            var events = [CGEvent]()
            player.posted = { events.append($0) }
            var completed = false
            let sequence = try player.sequence(args)
            queue.sync {
                player.play(sequence) { completed = true }
                precondition(player.busy)
                player.finish()
                precondition(!player.busy)
            }
            Thread.sleep(forTimeInterval:0.08)
            queue.sync {
                precondition(events.count == minimum && !completed)
                precondition(events.last?.type == .keyUp || events.last?.flags.isEmpty == true)
            }
        }
    }

    // Gliding must keep the exact distance, and a click must land where the motion ends.
    static func checkGlide() throws {
        let queue = DispatchQueue(label:"test.glide",qos:.userInteractive)
        let player = InputPlayer(queue:queue,simulate:true)
        var events = [CGEvent]()
        player.posted = { events.append($0) }
        func total(_ field: CGEventField) -> Int64 { events.reduce(0) { $0 + $1.getIntegerValueField(field) } }
        queue.sync { player.glide(.mouseMoved,x:40,y:-21); player.glide(.mouseMoved,x:3,y:1) }
        Thread.sleep(forTimeInterval:0.2)
        queue.sync {
            precondition(events.count > 4 && events.allSatisfy { $0.type == .mouseMoved })
            precondition(total(.mouseEventDeltaX) == 43 && total(.mouseEventDeltaY) == -20)
            precondition(events.allSatisfy { $0.getIntegerValueField(.mouseEventDeltaX) >= 0 })
            events.removeAll()
        }
        try queue.sync {
            player.glide(.leftMouseDragged,x:-120,y:7)
            precondition(events.count == 1)
            let end = try player.sequence(["dragEnd"])
            precondition(events.count == 2 && total(.mouseEventDeltaX) == -120 && total(.mouseEventDeltaY) == 7)
            precondition(end.events[0].type == .leftMouseUp && end.events[0].location == events[1].location)
        }
        Thread.sleep(forTimeInterval:0.05)
        queue.sync { precondition(events.count == 2) }
    }

    static func main() throws {
        try checkInput()
        try checkInterruption()
        try checkGlide()
        for good in ["Office2","42","a",String(repeating:"Z",count:32)] { precondition(Bonjour.valid(good)) }
        for bad in ["","Кухня","a b","a-b","test.local","a_1","a\n","２",String(repeating:"z",count:33)] {
            precondition(!Bonjour.valid(bad))
        }
        precondition(Bonjour.defaultSuffix("MacBook Air 2") == "macbookair2")
        precondition(Bonjour.defaultSuffix("Мак 42") == "mak42")
        precondition(Bonjour.defaultSuffix("🎧") == "mac")
        let first = "pengremote-office2.local"
        let secondName = "pengremote-office2-2.local"
        let options = Bonjour.candidates(suffix:"Office2",preferred:"pengremote-a31f82c4.local",local:nil)
        precondition(options.first == first && options[1] == secondName && Set(options).count == 10)
        precondition(Bonjour.candidates(suffix:"Office2",preferred:secondName,local:nil).first == secondName)
        precondition(Bonjour.candidates(suffix:"Office2",preferred:first,local:"PengRemote-Office2").first == secondName)
        precondition(Bonjour.candidates(suffix:"other",preferred:first,local:nil).first == "pengremote-other.local")
        let ip = "127.0.0.1:8765", alias = first + ":8765"
        precondition(!Server.accepts(host:secondName + ":8765",ip:ip,alias:alias,origin:nil,post:false))
        for target in [ip,alias] {
            precondition(Server.accepts(host:target,ip:ip,alias:alias,origin:"http://" + target,post:true))
        }
        for wrong in [ip,"other.local:8765",first + ":9999"] {
            precondition(!Server.accepts(host:alias,ip:ip,alias:alias,origin:"http://" + wrong,post:true))
        }
        precondition(!Server.accepts(host:alias,ip:ip,alias:nil,origin:nil,post:false))
        precondition(!Server.accepts(host:"other.local:8765",ip:ip,alias:alias,origin:nil,post:false))
        let failed = Bonjour()
        var fallback = false
        failed.start(device:"nonexistent-interface",ip:"127.0.0.1",suffix:"Office2",preferred:nil) { fallback = $0 == nil }
        precondition(fallback)
        precondition(Announcement.record(host:"mac.local:8765") == Data([19]) + Data("host=mac.local:8765".utf8))
        precondition(Announcement.record(host:String(repeating:"a",count:251)) == nil)
        let local = LAN(device:"lo0",ip:"127.0.0.1",mask:UInt32(0xff000000).bigEndian)
        precondition(local.contains(IPv4Address("127.0.0.1")!))
        precondition(!local.contains(IPv4Address("192.168.1.1")!))
        let server = try Server(lan:local,pin:"123456",assets:URL(fileURLWithPath:FileManager.default.currentDirectoryPath),
                                port:0,simulate:true)
        let ready = DispatchSemaphore(value:0)
        var host = ""
        server.state = { result in
            switch result {
            case .success(let address): host = address
            case .failure(let error): print(error)
            }
            ready.signal()
        }
        server.start()
        defer { server.stop() }
        guard ready.wait(timeout:.now()+5) == .success, !host.isEmpty else { throw TestError.failed("listen") }
        // The HTTP port must reject TLS before the five-second header timeout.
        let probe = NWConnection(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:UInt16(host.split(separator:":").last!)!)!,using:.tcp)
        let rejected = DispatchSemaphore(value:0)
        probe.start(queue:.global())
        probe.send(content:Data([0x16,0x03,0x01,0,1,1]),completion:.idempotent)
        probe.receive(minimumIncompleteLength:1,maximumLength:16) { data,_,done,error in
            if data?.isEmpty != false && (done || error != nil) { rejected.signal() }
        }
        guard rejected.wait(timeout:.now()+1) == .success else { throw TestError.failed("TLS probe timeout") }
        probe.cancel()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        let session = URLSession(configuration:config)
        func call(_ path: String, _ body: [String:Any]? = nil, status: Int = 200, origin: String? = nil, head: Bool = false) throws -> [String:Any] {
            var r = URLRequest(url:URL(string:"http://"+host+path)!)
            if head { r.httpMethod = "HEAD" }
            if let body {
                r.httpMethod = "POST"
                r.setValue("application/json",forHTTPHeaderField:"Content-Type")
                r.setValue(origin ?? "http://"+host,forHTTPHeaderField:"Origin")
                r.httpBody = try JSONSerialization.data(withJSONObject:body)
            }
            let done = DispatchSemaphore(value:0)
            let response = Response()
            session.dataTask(with:r) { data, res, err in
                response.code = (res as? HTTPURLResponse)?.statusCode ?? 0
                let policy = (res as? HTTPURLResponse)?.value(forHTTPHeaderField:"Content-Security-Policy")
                precondition(policy?.contains("frame-ancestors 'none'") == true)
                response.cache = (res as? HTTPURLResponse)?.value(forHTTPHeaderField:"Cache-Control")
                response.body = data ?? Data()
                done.signal()
            }.resume()
            guard done.wait(timeout:.now()+6) == .success, response.code == status, response.body.isEmpty == head else {
                throw TestError.failed("\(path) expected \(status), received \(response.code)")
            }
            let image = status == 200 && [".ico",".png",".svg"].contains(where:path.hasSuffix)
            precondition(response.cache == (image ? "private, max-age=86400" : "no-store"))
            if image && !head {
                let file = path.hasSuffix("precomposed.png") ? "apple-touch-icon.png" : String(path.split(separator:"/").last!)
                let aliases = ["apple-touch-icon-152x152.png":"touch-152.png", "apple-touch-icon-167x167.png":"touch-167.png"]
                let expected = try Data(contentsOf:URL(fileURLWithPath:"assets/" + (aliases[file] ?? file)))
                precondition(response.body == expected)
            }
            return (try? JSONSerialization.jsonObject(with:response.body) as? [String:Any]) ?? [:]
        }
        for path in ["/","/remote.js","/remote.css","/favicon.ico","/favicon-16.png","/favicon-32.png","/favicon-48.png","/favicon-192.png","/icon.png","/penguin.svg","/app.webmanifest","/touch-167.png","/touch-152.png","/apple-touch-icon.png"] {
            _ = try call(path)
        }
        _ = try call("/apple-touch-icon-precomposed.png")
        for path in ["/apple-touch-icon-152x152.png","/apple-touch-icon-167x167.png","/assets/favicon-16.png","/assets/favicon-32.png","/assets/favicon-48.png","/assets/penguin.svg","/assets/icon.png","/assets/favicon-192.png","/favicon.ico","/apple-touch-icon.png"] {
            _ = try call(path,head:true)
            _ = try call(path)
        }
        _ = try call("/assets/Info.plist",status:404)
        _ = try call("/Build.command",status:404)
        _ = try call("/ws",status:403)
        _ = try call("/login",["pin":"123456"],status:403,origin:"null")
        _ = try call("/login",["pin":"000000"],status:403)
        guard let token = try call("/login",["pin":"123456"])["token"] as? String else { throw TestError.failed("pin") }
        let finished = DispatchSemaphore(value:0)
        Task.detached { [host] in
            do {
                try await checkSocket(host,token,session)
                finished.signal()
            } catch { print("WebSocket failure",error); exit(1) }
        }
        guard finished.wait(timeout:.now()+30) == .success else { throw TestError.failed("WebSocket timeout") }
        let user = ["token":token]
        _ = try call("/session",user)
        server.onVolume { _ in false }
        _ = try call("/command",["token":token,"cmd":"up"])
        _ = try call("/command",["token":token,"cmd":"mute"])
        server.setVolumeArrows(false)
        _ = try call("/command",["token":token,"cmd":"mute"],status:409)
        let volume = try call("/command",["token":token,"cmd":"down"],status:409)
        precondition(volume["error"] as? String == "Громкость регулируется на телевизоре")
        server.onVolume { _ in true }
        _ = try call("/command",["token":token,"cmd":"down"])
        guard let second = try call("/login",["pin":"123456"])["token"] as? String else { throw TestError.failed("second") }
        let devices = server.devices
        precondition(devices.count == 2 && devices[1].address == "127.0.0.1")
        _ = try call("/command",["token":second,"cmd":"dragStart"])
        server.disconnect(devices[1].id)
        precondition(server.devices.count == 1)
        _ = try call("/session",["token":second],status:403)
        _ = try call("/session",user)
        func command(_ cmd:String, _ params:[String:Any] = [:], _ code:Int = 200) throws {
            var d = params
            d["token"] = token
            d["cmd"] = cmd
            _ = try call("/command",d,status:code)
        }
        try command("other",[:],400)
        try command("move",["x":false,"y":0],400)
        try command("move",["x":151,"y":0],400)
        for cmd in ["play","click","right","spaceRight","dragStart"] { try command(cmd) }
        try command("drag",["x":2,"y":4])
        Thread.sleep(forTimeInterval:1.05)
        try command("drag",["x":2,"y":4],409)
        let text = ["id":String(repeating:"a",count:24),"text":"Тест Hello 🙂"]
        try command("text",text)
        try command("text",text,409)
        try command("key",["id":String(repeating:"b",count:24),"key":"left","mods":16])
        try command("repeat",["id":String(repeating:"d",count:24),"key":"backspace","count":200])
        for (key,count) in [("backspace",257),("backspace",1),("a",5)] {
            try command("repeat",["id":String(repeating:"e",count:24),"key":key,"count":count],400)
        }
        for (length,expected) in [(7,7),(nil,nil)] as [(Int?,Int?)] {
            server.onFieldLength { length }
            let field = try call("/command",["token":token,"cmd":"field","id":String(repeating:length == nil ? "f" : "1",count:24)])
            precondition(field["length"] as? Int == expected)
        }
        precondition(FocusedField.count("\u{200B}\n") == 0 && FocusedField.count("да\n") == 3)
        let erase = try MacInput.events(["repeat","backspace","3"])
        precondition(erase.map(\.type) == [.keyDown,.keyUp,.keyDown,.keyUp,.keyDown,.keyUp])
        precondition(erase.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 51 && $0.flags.isEmpty })
        // Long text must not hold up the network or another device's pointer.
        guard let other = try call("/login",["pin":"123456"])["token"] as? String else { throw TestError.failed("other") }
        let typed = DispatchSemaphore(value:0)
        var long = URLRequest(url:URL(string:"http://"+host+"/command")!)
        long.httpMethod = "POST"
        long.setValue("application/json",forHTTPHeaderField:"Content-Type")
        long.setValue("http://"+host,forHTTPHeaderField:"Origin")
        long.httpBody = try JSONSerialization.data(withJSONObject:["token":token,"cmd":"text","id":String(repeating:"c",count:24),
                                                                 "text":String(repeating:"a",count:256)])
        session.dataTask(with:long) { _,response,_ in
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            typed.signal()
        }.resume()
        Thread.sleep(forTimeInterval:0.05)
        _ = try call("/pairing")
        _ = try call("/command",["token":other,"cmd":"move","x":1,"y":1])
        precondition(typed.wait(timeout:.now()) == .timedOut)
        _ = try call("/command",["token":other,"cmd":"click"])
        precondition(typed.wait(timeout:.now()+0.2) == .success)
        // Limits are separate for each session and for unauthenticated requests.
        Thread.sleep(forTimeInterval:1.05)
        for _ in 0..<30 { _ = try call("/session",["token":"unknown"],status:403) }
        _ = try call("/session",["token":"unknown"],status:429)
        for _ in 0..<60 {
            _ = try call("/session",user)
            _ = try call("/session",["token":other])
        }
        // Idle connections give way to a new page.
        let port = NWEndpoint.Port(rawValue:UInt16(host.split(separator:":").last!)!)!
        let idle = (0..<20).map { _ in NWConnection(host:"127.0.0.1",port:port,using:.tcp) }
        for connection in idle { connection.start(queue:.global()) }
        Thread.sleep(forTimeInterval:0.2)
        _ = try call("/pairing")
        for connection in idle { connection.cancel() }
        server.reset(pin:"")
        // Let the client notice that its pooled connections were closed.
        Thread.sleep(forTimeInterval:0.1)
        _ = try call("/session",user,status:403)
        let policy = try call("/pairing")
        precondition(policy["pinRequired"] as? Bool == false)
        let next = try call("/login",["pin":""])
        guard let nextToken = next["token"] as? String else { throw TestError.failed("pin off") }
        _ = try call("/logout",["token":nextToken])
        _ = try call("/session",["token":nextToken],status:403)
        server.reset(pin:"654321")
        var issued = [String]()
        for _ in 0..<9 {
            let login = try call("/login",["pin":"654321"])
            issued.append(login["token"] as! String)
        }
        precondition(server.devices.count == 8)
        _ = try call("/session",["token":issued[0]],status:403)
        _ = try call("/session",["token":issued[1]])
        server.reset(pin:"654321")
        _ = try call("/session",["token":issued[8]],status:403)
        // A device remembered after a PIN login signs in with its key.
        let saved = Saved()
        server.onTrustedChange { saved.list = $0 }
        let key = P256.Signing.PrivateKey()
        let publicKey = key.publicKey.x963Representation.base64EncodedString()
        _ = try call("/trust",["token":"unknown","key":publicKey,"name":""],status:403)
        let paired = try call("/login",["pin":"654321"])["token"] as! String
        _ = try call("/trust",["token":paired,"key":"AAAA","name":""],status:400)
        let id = try call("/trust",["token":paired,"key":publicKey,"name":" Мой\niPhone "])["device"] as! String
        precondition(server.devices.count == 1 && server.devices[0].trusted && saved.list.map(\.id) == [id])
        precondition(server.devices[0].title == "Мой iPhone" && saved.list[0].name == "Браузер")
        // The same device may change its name.
        _ = try call("/trust",["token":paired,"key":publicKey,"name":String(repeating:"я",count:60)])
        precondition(saved.list.count == 1 && saved.list[0].title?.count == 40)
        // Entries saved before names existed still load.
        let old = #"[{"id":"a","key":"AAAA","name":"iPhone","added":0,"lastSeen":0}]"#
        let loaded = try JSONDecoder().decode([TrustedDevice].self,from:Data(old.utf8))
        precondition(loaded[0].title == nil)
        func signed(_ key: P256.Signing.PrivateKey, _ target: String, _ nonce: String) throws -> [String:Any] {
            let proof = try key.signature(for:TrustedDevice.message(host:target,nonce:nonce))
            return ["device":id,"nonce":nonce,"signature":proof.derRepresentation.base64EncodedString()]
        }
        func nonce() throws -> String { try call("/challenge",["device":id])["nonce"] as! String }
        server.reset(pin:"654321")
        Thread.sleep(forTimeInterval:0.1)
        _ = try call("/session",["token":paired],status:403)
        _ = try call("/challenge",["device":"unknown"],status:403)
        // Another key, another address, an invented challenge and a repeated one.
        _ = try call("/login",signed(P256.Signing.PrivateKey(),host,nonce()),status:403)
        _ = try call("/login",signed(key,"192.168.1.1:8765",nonce()),status:403)
        _ = try call("/login",signed(key,host,"invented"),status:403)
        let once = try signed(key,host,nonce())
        let renewed = try call("/login",once)["token"] as! String
        _ = try call("/session",["token":renewed])
        _ = try call("/login",once,status:403)
        // A second login replaces the first session of the same device.
        let latest = try call("/login",signed(key,host,nonce()))["token"] as! String
        _ = try call("/session",["token":renewed],status:403)
        precondition(server.devices.count == 1)
        // Disconnecting forgets the device.
        let pending = try signed(key,host,nonce())
        server.disconnect(server.devices[0].id)
        precondition(saved.list.isEmpty && server.devices.isEmpty)
        _ = try call("/session",["token":latest],status:403)
        _ = try call("/login",pending,status:403)
        _ = try call("/challenge",["device":id],status:403)
        // Without a PIN nobody is remembered.
        server.reset(pin:"")
        Thread.sleep(forTimeInterval:0.1)
        let open = try call("/login",["pin":""])["token"] as! String
        _ = try call("/trust",["token":open,"key":publicKey,"name":""],status:409)
        server.reset(pin:"654321")
        Thread.sleep(forTimeInterval:0.1)
        let again = try call("/login",["pin":"654321"])["token"] as! String
        _ = try call("/trust",["token":again,"key":publicKey,"name":""])
        _ = try call("/forget",["token":again])
        precondition(saved.list.isEmpty && server.devices.isEmpty)
        server.reset(pin:"654321")
        Thread.sleep(forTimeInterval:0.1)
        for _ in 0..<6 { _ = try call("/login",["pin":"111111"],status:403) }
        _ = try call("/login",["pin":"111111"],status:429)
        print("Native loopback checks passed. No system events sent.")
    }
    static func checkSocket(_ host:String,_ token:String,_ session:URLSession) async throws {
        var codec = WebSocket()
        var fragments = Data([0x01,0x81,1,2,3,4,0x7a,0x80,0x81,1,2,3,4,0x7c])
        guard case .text(let joined) = try codec.next(&fragments), joined == Data("{}".utf8),
              fragments.isEmpty else { throw TestError.failed("fragmented message") }
        for var invalid in [Data([0x81,0x01,0]), Data([0x81,0xfe,0x10,0])] {
            do {
                _ = try codec.next(&invalid)
                throw TestError.failed("unmasked or oversized frame")
            } catch WebSocket.Invalid.frame {}
        }
        let origin = "http://" + host
        var upgrade = URLRequest(url:URL(string:"ws://" + host + "/ws")!)
        upgrade.setValue(origin,forHTTPHeaderField:"Origin")
        let ws = session.webSocketTask(with:upgrade)
        ws.resume()
        defer { ws.cancel(with:.normalClosure,reason:nil) }
        let body = try JSONSerialization.data(withJSONObject:["cmd":"move","x":1,"y":1,"token":token])
        var request = URLRequest(url:URL(string:origin+"/command")!)
        request.httpMethod = "POST"
        request.setValue(origin,forHTTPHeaderField:"Origin")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = body
        let text = String(decoding:body,as:UTF8.self)
        func exchange(_ payload:String,_ status:Int) async throws {
            try await ws.send(.string(payload))
            guard case .string(let value) = try await ws.receive(),
                  let result = try JSONSerialization.jsonObject(with:Data(value.utf8)) as? [Any],
                  result.first as? Int == status else { throw TestError.failed("WebSocket reply") }
        }
        try await exchange(text,200)
        try await exchange("{\"cmd\":\"session\",\"token\":\"\(token)\"}",200)
        if ProcessInfo.processInfo.environment["PENG_BENCH"] == "1" {
            var samples = [[Double](),[Double]()]
            for i in 0..<410 {
                try await Task.sleep(nanoseconds:17_000_000)
                let start = ProcessInfo.processInfo.systemUptime
                if i%2 == 0 {
                    let (_,response) = try await session.data(for:request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TestError.failed("HTTP") }
                } else { try await exchange(text,200) }
                if i >= 10 { samples[i%2].append((ProcessInfo.processInfo.systemUptime-start)*1000) }
            }
            for (name,times) in zip(["HTTP","WebSocket"],samples) {
                let t = times.sorted()
                print(name,String(format:"n=200 p50 %.3f p95 %.3f max %.3f ms",t[99],t[189],t[199]))
            }
            try await Task.sleep(nanoseconds:1_050_000_000)
        }
        try await exchange(#"{"cmd":"click","token":"invalid"}"#,403)
    }

    final class Response: @unchecked Sendable { var cache: String?; var code = 0; var body = Data() }
    final class Saved: @unchecked Sendable { var list = [TrustedDevice]() }
    enum TestError: Error { case failed(String) }
}
