import AppKit
import AudioToolbox
import Carbon.HIToolbox
import IOKit.hidsystem

enum InputError: Error { case invalid, unavailable }

struct MacInput {
    static func target(from origin: CGPoint, to next: CGPoint, screens: [CGRect]) -> CGPoint {
        // Preserve transitions onto an adjacent display, including negative origins.
        if screens.contains(where: { $0.contains(next) }) { return next }
        guard let screen = screens.first(where: { $0.contains(origin) }) else { return next }
        return CGPoint(x: min(max(next.x, screen.minX), screen.maxX - 1),
                       y: min(max(next.y, screen.minY), screen.maxY - 1))
    }

    static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
    }

    static let keyboardCodes: [String: Int] = [
        "return": kVK_Return, "backspace": kVK_Delete, "delete": kVK_ForwardDelete,
        "tab": kVK_Tab, "escape": kVK_Escape, "space": kVK_Space,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageUp": kVK_PageUp, "pageDown": kVK_PageDown,
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
        "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1,
        "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "minus": kVK_ANSI_Minus, "equal": kVK_ANSI_Equal, "lbracket": kVK_ANSI_LeftBracket, "rbracket": kVK_ANSI_RightBracket,
        "backslash": kVK_ANSI_Backslash, "semicolon": kVK_ANSI_Semicolon, "quote": kVK_ANSI_Quote, "comma": kVK_ANSI_Comma,
        "period": kVK_ANSI_Period, "slash": kVK_ANSI_Slash, "grave": kVK_ANSI_Grave,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4,
        "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7, "F8": kVK_F8,
        "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12
    ]

    static let functionKeys = ["left":"home", "right":"end", "up":"pageUp",
                               "down":"pageDown", "backspace":"delete"]

    static func keyboard(_ args: [String]) throws -> [CGEvent] {
        func pair(_ code: Int, flags: CGEventFlags, units: [UInt16] = []) throws -> [CGEvent] {
            try [true, false].map { down in
                guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code),
                                      keyDown: down) else { throw InputError.unavailable }
                e.flags = flags
                if !units.isEmpty {
                    e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                return e
            }
        }
        if args.first == "text" {
            guard args.count == 2, let bytes = Data(base64Encoded: args[1]),
                  let text = String(data: bytes, encoding: .utf8), !text.isEmpty,
                  text.utf16.count <= 256, !text.unicodeScalars.contains(where: {
                      $0.value < 32 || (127...159).contains($0.value) || (0x2028...0x2029).contains($0.value)
                  }) else { throw InputError.invalid }
            // Keep each composed character together, including surrogate pairs and emoji.
            return try text.flatMap { character -> [CGEvent] in
                let units = Array(String(character).utf16)
                guard units.count <= 20 else { throw InputError.invalid }
                return try pair(0, flags: [], units: units)
            }
        }
        guard args.count == 3, let bits = Int(args[2]), (0...31).contains(bits) else {
            throw InputError.invalid
        }
        let name = bits & 16 == 0 ? args[1] : (functionKeys[args[1]] ?? args[1])
        guard let code = keyboardCodes[name] else { throw InputError.invalid }
        let modifiers: [(Int, Int, CGEventFlags)] = [
            (16, kVK_Function, .maskSecondaryFn),
            (2, kVK_Control, .maskControl), (4, kVK_Option, .maskAlternate),
            (1, kVK_Shift, .maskShift), (8, kVK_Command, .maskCommand)
        ].filter { bits & $0.0 != 0 }
        func modifier(_ key: Int, down: Bool, flags: CGEventFlags) throws -> CGEvent {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key),
                                  keyDown: down) else { throw InputError.unavailable }
            e.type = .flagsChanged
            e.flags = flags
            return e
        }
        // Build the whole chord before posting, including release in reverse order.
        var flags: CGEventFlags = []
        var result: [CGEvent] = []
        for (_, key, flag) in modifiers {
            flags.insert(flag)
            result.append(try modifier(key, down: true, flags: flags))
        }
        var active = flags
        if ["left","right","up","down"].contains(name) {
            active.formUnion([.maskSecondaryFn, .maskNumericPad])
        } else if name.hasPrefix("F") || ["home","end","pageUp","pageDown","delete"].contains(name) {
            active.insert(.maskSecondaryFn)
        }
        result += try pair(code, flags: active)
        for (_, key, flag) in modifiers.reversed() {
            flags.remove(flag)
            result.append(try modifier(key, down: false, flags: flags))
        }
        return result
    }

    static func pointer(_ type: CGEventType, from origin: CGPoint, x: Int, y: Int) throws -> CGEvent {
        let next = target(from: origin, to: CGPoint(x: origin.x + CGFloat(x), y: origin.y + CGFloat(y)), screens: displays())
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: next, mouseButton: .left) else {
            throw InputError.unavailable
        }
        // Keep physical direction even when already at the edge of a display.
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(x))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(y))
        return event
    }

    static func events(_ args: [String], at position: CGPoint? = nil) throws -> [CGEvent] {
        guard let command = args.first else { throw InputError.invalid }
        if command == "text" || command == "key" { return try keyboard(args) }
        if command == "repeat" {
            guard args.count == 3, ["left","right","backspace"].contains(args[1]),
                  let count = Int(args[2]), (2...256).contains(count) else { throw InputError.invalid }
            return try (0..<count).flatMap { _ in try keyboard(["key",args[1],"0"]) }
        }
        let keys = ["back": kVK_LeftArrow, "forward": kVK_RightArrow,
                    "full": kVK_ANSI_F, "esc": kVK_Escape,
                    "zoomIn": kVK_ANSI_Equal, "zoomOut": kVK_ANSI_Minus]
        let media = ["play": NX_KEYTYPE_PLAY, "up": NX_KEYTYPE_SOUND_UP,
                     "down": NX_KEYTYPE_SOUND_DOWN, "mute": NX_KEYTYPE_MUTE]
        guard args.count == (["move", "scroll", "drag"].contains(command) ? 3 : 1) else { throw InputError.invalid }
        func checked(_ event: CGEvent?) throws -> CGEvent {
            guard let event else { throw InputError.unavailable }
            return event
        }
        let arrows = ["spaceLeft": kVK_LeftArrow, "spaceRight": kVK_RightArrow,
                      "mission": kVK_UpArrow, "windows": kVK_DownArrow]
        if let key = arrows[command] {
            // Mission Control registers its arrows with Carbon controlKey | kEventKeyModifierFnMask.
            // Mark the arrow as a function key without pressing a separate Fn key.
            let arrowFlags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
            let sequence: [(Int, Bool, CGEventFlags)] = [
                (kVK_Control, true, .maskControl), (key, true, arrowFlags),
                (key, false, arrowFlags), (kVK_Control, false, [])
            ]
            return try sequence.map { code, down, mask in
                let event = try checked(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
                event.flags = mask
                return event
            }
        }
        // Construct both halves before posting either event.
        if let key = keys[command] {
            return try [true, false].map { down in
                let event = try checked(CGEvent(keyboardEventSource: nil,
                                                virtualKey: CGKeyCode(key), keyDown: down))
                if command.hasPrefix("zoom") { event.flags = .maskCommand }
                else { event.flags = [] }
                return event
            }
        }
        if let key = media[command] {
            // Auxiliary control events. Delivery depends on the macOS media session.
            return try [NX_KEYDOWN, NX_KEYUP].map { state in
                let flags = Int(state) << 8
                let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                    context: nil, subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),
                    data1: (Int(key) << 16) | flags, data2: -1)
                return try checked(event?.cgEvent)
            }
        }
        let point = try position ?? checked(CGEvent(source: nil)).location
        let types: [CGEventType]
        switch command {
        case "move", "drag", "scroll":
            guard let x = Int(args[1]), let y = Int(args[2]),
                  (-150...150).contains(x), (-150...150).contains(y) else { throw InputError.invalid }
            if command == "scroll" {
                return [try checked(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                    wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0))]
            }
            return [try pointer(command == "drag" ? .leftMouseDragged : .mouseMoved, from: point, x: x, y: y)]
        case "dragStart": types = [.leftMouseDown]
        case "dragEnd": types = [.leftMouseUp]
        case "right": types = [.rightMouseDown, .rightMouseUp]
        case "click", "secondClick": types = [.leftMouseDown, .leftMouseUp]
        default: throw InputError.invalid
        }
        return try types.map { type in
            let event = try checked(CGEvent(mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: point, mouseButton: command == "right" ? .right : .left))
            if command == "secondClick" {
                event.setIntegerValueField(.mouseEventClickState, value: 2)
            }
            return event
        }
    }
}

// Posts events on the server queue. Pauses between key events use a timer instead of sleeping,
// so the network, the drag watchdog and other clients keep running.
final class InputPlayer {
    struct Sequence {
        let events: [CGEvent]
        let pause: DispatchTimeInterval?
        let text: Bool
    }

    private let queue: DispatchQueue
    private let simulate: Bool
    private var current: Sequence?
    private var index = 0
    private var generation = 0
    private var done: (() -> Void)?
    var posted: ((CGEvent) -> Void)?

    init(queue: DispatchQueue, simulate: Bool) {
        self.queue = queue
        self.simulate = simulate
    }

    var busy: Bool { current != nil }
    var allowed: Bool { simulate || CGPreflightPostEventAccess() }

    // Wi-Fi delivers motion unevenly. Spread each delta over short steps to hide the gaps.
    private var glideType = CGEventType.mouseMoved
    private var restX = 0, restY = 0
    private var glideTimer: DispatchSourceTimer?
    // The system may report the previous position right after an event has been posted.
    private var last: (point: CGPoint, time: TimeInterval)?
    private var position: CGPoint? {
        guard let last, ProcessInfo.processInfo.systemUptime - last.time < 0.1 else { return nil }
        return last.point
    }

    func glide(_ type: CGEventType, x: Int, y: Int) {
        if type != glideType { settle() }
        glideType = type
        restX += x
        restY += y
        guard glideTimer == nil else { return }
        advance()
        guard restX != 0 || restY != 0 else { return }
        let timer = DispatchSource.makeTimerSource(flags:.strict,queue:queue)
        timer.schedule(deadline:.now()+0.004,repeating:0.004,leeway:.nanoseconds(0))
        timer.setEventHandler { [weak self] in self?.advance() }
        glideTimer = timer
        timer.resume()
    }

    private func advance() {
        func share(_ rest: Int) -> Int { abs(rest) <= 1 ? rest : rest * 3 / 10 == 0 ? rest.signum() : rest * 3 / 10 }
        shift(share(restX),share(restY))
        if restX == 0 && restY == 0 {
            glideTimer?.cancel()
            glideTimer = nil
        }
    }

    private func shift(_ x: Int, _ y: Int) {
        restX -= x
        restY -= y
        guard x != 0 || y != 0, let origin = position ?? CGEvent(source:nil)?.location,
              let event = try? MacInput.pointer(glideType,from:origin,x:x,y:y) else { return }
        post(event)
        last = (event.location,ProcessInfo.processInfo.systemUptime)
    }

    // Finish the motion at once, so that a click lands where the finger stopped.
    func settle() {
        glideTimer?.cancel()
        glideTimer = nil
        shift(restX,restY)
    }

    func sequence(_ args: [String]) throws -> Sequence {
        settle()
        let events = try MacInput.events(args,at:position)
        // Both are series of separate presses, so an interrupted one may stop after any of them.
        let text = args.first == "text" || args.first == "repeat"
        let mouse = events.count <= 2 && events.first?.type != .keyDown && events.first?.type.rawValue != 14
        let pause: DispatchTimeInterval? = mouse ? nil : .milliseconds(text ? 1 : events.count > 2 ? 18 : 35)
        return Sequence(events:events,pause:pause,text:text)
    }

    // Mouse events go out at once, even while a key sequence is playing.
    func play(_ sequence: Sequence, done: @escaping () -> Void) {
        guard sequence.pause != nil else {
            sequence.events.forEach(post)
            done()
            return
        }
        precondition(!busy)
        current = sequence
        index = 0
        generation += 1
        self.done = done
        step(generation)
    }

    private func step(_ turn: Int) {
        guard turn == generation, let sequence = current, let pause = sequence.pause else { return }
        post(sequence.events[index])
        index += 1
        if index < sequence.events.count {
            queue.asyncAfter(deadline:.now()+pause) { [weak self] in self?.step(turn) }
            return
        }
        let finished = done
        current = nil
        done = nil
        finished?()
    }

    // Never leave a key or modifier pressed. Unsent text is dropped.
    func finish() {
        settle()
        guard let sequence = current else { return }
        let end = sequence.text ? index + index % 2 : sequence.events.count
        sequence.events[index..<end].forEach(post)
        generation += 1
        current = nil
        done = nil
    }

    private func post(_ event: CGEvent) {
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        posted?(event)
        if !simulate {
            event.post(tap: event.type.rawValue == 14 ? .cgSessionEventTap : .cghidEventTap)
        }
    }
}

/// Tells whether a message was sent: the text field that has the focus becomes shorter.
/// Only the length is read out, and never for password fields.
enum FocusedField {
    static func length() -> Int? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system,0.4)
        guard let focused = value(system,kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field,0.4)
        let role = value(field,kAXRoleAttribute) as? String
        guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole,
              value(field,kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let text = value(field,kAXValueAttribute) as? String else { return nil }
        return count(text)
    }

    /// An empty rich text field often still holds a line break or an invisible character.
    static func count(_ text: String) -> Int {
        let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{200B}\u{FEFF}\u{FFFC}"))
        return text.trimmingCharacters(in:blank).isEmpty ? 0 : text.utf16.count
    }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element,name as CFString,&result) == .success ? result : nil
    }
}

/// Sound over HDMI often has no volume on the Mac: the TV sets it.
enum Volume {
    /// Returns what to press instead, or nothing when it is left to the TV. Video players use M to mute.
    static func arguments(_ args: [String], arrows: Bool, adjustable: (String) -> Bool) -> [String]? {
        guard let command = args.first, ["up","down","mute"].contains(command), !adjustable(command) else { return args }
        return arrows ? ["key",command == "mute" ? "m" : command,"0"] : nil
    }

    static func adjustable(_ command: String) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&device) == noErr,
              device != kAudioObjectUnknown else { return true }
        address.mScope = kAudioObjectPropertyScopeOutput
        let volume = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        return (command == "mute" ? [kAudioDevicePropertyMute,volume] : [volume]).contains { selector in
            address.mSelector = selector
            var settable = DarwinBoolean(false)
            return AudioObjectHasProperty(device,&address)
                && AudioObjectIsPropertySettable(device,&address,&settable) == noErr && settable.boolValue
        }
    }
}
