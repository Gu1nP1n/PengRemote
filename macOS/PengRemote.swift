import SwiftUI
import AppKit
import ApplicationServices
import CoreImage.CIFilterBuiltins

@main
struct PengRemote: App {
    @NSApplicationDelegateAdaptor(Controller.self) var controller

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    @Published var choices = [LAN]()
    @Published var selected: LAN?
    @Published var address = ""
    @Published var localAddress = ""
    @Published var qrAddress = ""
    private let bonjour = Bonjour()
    private let announcement = Announcement()
    let updates = Updates()
    @Published private(set) var customSuffix = UserDefaults.standard.string(forKey:"customBonjourSuffix") ?? ""
    private var advertisedSuffix = ""

    func saveSuffix(_ value: String) {
        guard value.isEmpty || Bonjour.valid(value) else { return }
        customSuffix = value.lowercased()
        let defaults = UserDefaults.standard
        if value.isEmpty { defaults.removeObject(forKey:"customBonjourSuffix") }
        else { defaults.set(customSuffix,forKey:"customBonjourSuffix") }
        if let server, let selected, !address.isEmpty { advertise(server,on:selected) }
    }

    private var resumeDevice: String?

    func selectQR(_ url: String) {
        qrAddress = url
        qr = url.isEmpty ? nil : Self.makeQR(url)
    }

    private func advertise(_ service: Server, on network: LAN) {
        service.setBonjourName(nil)
        announcement.stop()
        localAddress = ""
        selectQR(address)
        message = "IP доступен · регистрация Bonjour…"
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey:"bonjourName")
        advertisedSuffix = customSuffix.isEmpty ? Bonjour.computerSuffix : customSuffix
        bonjour.start(device:network.device,ip:network.ip,suffix:advertisedSuffix,preferred:previous) { [weak self,weak service] name in
            guard let self, let service, self.server === service else { return }
            service.setBonjourName(name)
            guard let port = URL(string:self.address)?.port else { return }
            self.announcement.start(device:network.device,name:Host.current().localizedName ?? "Mac",
                                    host:"\(name ?? network.ip):\(port)",port:UInt16(port))
            guard let name else {
                self.localAddress = ""
                self.selectQR(self.address)
                self.message = "Bonjour недоступен · используйте IP"
                return
            }
            self.localAddress = "http://\(name):\(port)"
            self.selectQR(self.localAddress)
            self.message = "Пульт доступен"
            defaults.set(name,forKey:"bonjourName")
        }
    }

    @objc private func didWake(_ notification: Notification) {
        let old = server
        refresh()
        if let service = server, old === service, let selected, !address.isEmpty {
            advertise(service,on:selected)
        }
    }
    @Published var pin = ""
    @Published var language = UserDefaults.standard.string(forKey:"macLanguage") ?? "ru" {
        didSet {
            UserDefaults.standard.set(language,forKey:"macLanguage")
            preferencesWindow?.title = t("Настройки PengRemote")
        }
    }

    /// On until the owner turns it off.
    @Published var volumeArrows = UserDefaults.standard.object(forKey:"volumeArrows") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(volumeArrows,forKey:"volumeArrows")
            server?.setVolumeArrows(volumeArrows)
        }
    }

    static let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    private static let english = Bundle.main.path(forResource:"en",ofType:"lproj").flatMap(Bundle.init(path:))

    func t(_ text: String) -> String {
        guard language == "en", let bundle = Self.english else { return text }
        if text.hasPrefix("Ошибка запуска: ") {
            return t("Ошибка запуска") + text.dropFirst("Ошибка запуска".count)
        }
        return bundle.localizedString(forKey:text,value:text,table:nil)
    }

    @Published var message = "Поиск домашней сети…"
    @Published var permitted = false
    @Published var starting = false
    @Published var qr: NSImage?
    @Published var devices = [RemoteDevice]()
    @Published private(set) var trusted = UserDefaults.standard.data(forKey:"trustedDevices")
        .flatMap { try? JSONDecoder().decode([TrustedDevice].self,from:$0) } ?? []
    private var item: NSStatusItem?
    private let panel = NSPopover()
    private var preferencesWindow: NSWindow?
    private var waitingForNetwork = false
    private var manuallyStopped: Bool {
        get { UserDefaults.standard.bool(forKey:"serverManuallyStopped") }
        set { UserDefaults.standard.set(newValue,forKey:"serverManuallyStopped") }
    }

    func openPreferences() {
        panel.performClose(nil)
        NSApp.activate(ignoringOtherApps:true)
        if let window = preferencesWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let content = NSHostingController(rootView:PreferencesView(model:self))
        let window = NSWindow(contentViewController:content)
        window.title = t("Настройки PengRemote")
        window.styleMask = [.titled,.closable,.miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(content.view.fittingSize)
        window.center()
        preferencesWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === preferencesWindow {
            preferencesWindow = nil
        }
    }

    func toggleServer() {
        manuallyStopped = server != nil
        waitingForNetwork = false
        if manuallyStopped { stop() } else { start() }
    }

    @objc private func togglePanel() {
        if panel.isShown { panel.performClose(nil) } else { openPanel() }
    }

    private func openPanel(attempt: Int = 0) {
        guard let button = item?.button else { return }
        // The status item may still be at the screen origin during launch.
        guard let window = button.window, let screen = window.screen,
              button.bounds.width > 0,
              abs(window.convertToScreen(button.convert(button.bounds,to:nil)).maxY - screen.frame.maxY) < 60 else {
            if attempt < 30 {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { [weak self] in
                    self?.openPanel(attempt:attempt+1)
                }
            }
            return
        }
        refresh()
        NSApp.activate(ignoringOtherApps:true)
        if !panel.isShown { panel.show(relativeTo:button.bounds,of:button,preferredEdge:.minY) }
        panel.contentViewController?.view.window?.makeKey()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel()
        return false
    }

    private func saveTrusted(_ value: [TrustedDevice]) {
        trusted = value
        UserDefaults.standard.set(try? JSONEncoder().encode(value),forKey:"trustedDevices")
    }

    func forget(_ device: TrustedDevice) {
        saveTrusted(trusted.filter { $0.id != device.id })
        server?.forget(device.id)
        devices = server?.devices ?? []
    }

    func disconnect(_ device: RemoteDevice) {
        server?.disconnect(device.id)
        devices = server?.devices ?? []
    }

    private var server: Server?
    private var timer: Timer?

    private func freshPIN() -> String {
        var next = String(Int.random(in:100000...999999))
        while next == pin { next = String(Int.random(in:100000...999999)) }
        return next
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(didWake(_:)),
            name:NSWorkspace.didWakeNotification,object:nil)
        waitingForNetwork = !manuallyStopped
        refresh()
        updates.start()
        let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item = status
        status.button?.image = NSImage(systemSymbolName:"rectangle.and.hand.point.up.left",accessibilityDescription:"PengRemote")
            ?? NSImage(systemSymbolName:"cursorarrow",accessibilityDescription:"PengRemote")
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        panel.behavior = .transient
        panel.animates = false
        panel.contentViewController = NSHostingController(rootView:RemotePanel(model:self,updates:updates))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { self.openPanel() }
        timer = Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        stop()
    }

    func refresh() {
        let currentDevices = server?.devices ?? []
        if devices != currentDevices { devices = currentDevices }
        checkAccess()
        guard permitted else {
            if server != nil || resumeDevice != nil { stop() }
            if !restarting { message = "Настройка доступа" }
            return
        }
        let current = LAN.available()
        if let server, let selected, current.contains(selected), !address.isEmpty,
           customSuffix.isEmpty, advertisedSuffix != Bonjour.computerSuffix {
            advertise(server,on:selected)
        }
        guard current != choices || current.isEmpty else { return }
        choices = current
        if let selected, current.contains(selected), resumeDevice == nil { return }
        let resume = server != nil ? selected?.device : resumeDevice
        stop()
        resumeDevice = resume
        if let resume {
            let matches = current.filter { $0.device == resume }
            if matches.count == 1 {
                selected = matches[0]
                start()
                return
            }
        }
        selected = current.count == 1 ? current.first : nil
        if waitingForNetwork && !current.isEmpty {
            waitingForNetwork = false
            if selected != nil { start(); return }
        }
        if manuallyStopped && selected != nil { message = "Пульт остановлен"; return }
        message = current.isEmpty ? "Нет подключения к домашней сети" :
            current.count > 1 ? "Выберите домашнюю сеть" : "Адрес изменился. Запустите пульт."
    }

    func start() {
        guard permitted, let selected, choices.contains(selected), server == nil,
              let resources = Bundle.main.resourceURL else { return }
        resumeDevice = nil
        pin = freshPIN()
        starting = true
        message = "Запуск…"
        do {
            let service = try Server(lan:selected,pin:pin,trusted:trusted,assets:resources)
            server = service
            service.setVolumeArrows(volumeArrows)
            service.onTrustedChange { [weak self,weak service] value in
                DispatchQueue.main.async {
                    guard let self, let service, self.server === service else { return }
                    self.saveTrusted(value)
                }
            }
            service.state = { [weak self,weak service] result in
                DispatchQueue.main.async {
                    guard let self, let service, self.server === service else { return }
                    self.starting = false
                    switch result {
                    case .success(let host):
                        self.address = "http://" + host
                        self.advertise(service,on:selected)
                    case .failure:
                        let wasRunning = !self.address.isEmpty
                        self.stop()
                        if wasRunning {
                            self.resumeDevice = selected.device
                            self.choices = []
                            self.selected = nil
                            self.message = "Восстановление соединения…"
                        } else {
                            self.message = "Проверьте сеть и порт 8765. Закройте другую копию PengRemote."
                        }
                    }
                }
            }
            service.start()
        } catch {
            stop()
            message = "Ошибка запуска" + ": " + error.localizedDescription
        }
    }

    func stop() {
        resumeDevice = nil
        bonjour.stop()
        announcement.stop()
        localAddress = ""
        qrAddress = ""
        server?.stop()
        server = nil
        devices = []
        qr = nil
        address = ""
        pin = ""
        starting = false
        message = "Пульт остановлен"
    }
    var pinProtected: Bool { address.isEmpty || !pin.isEmpty }

    func restoreRemoteDefaults() {
        if !pinProtected { updatePIN(enabled:true) }
        if !customSuffix.isEmpty { saveSuffix("") }
    }

    func updatePIN(enabled: Bool) {
        guard !address.isEmpty else { return }
        let next = enabled ? freshPIN() : ""
        server?.reset(pin:next)
        devices = []
        pin = next
    }
    private var waitingForAccess = false
    private var requesting = false
    private var restarting = false

    func applicationDidBecomeActive(_ notification: Notification) {
        if item != nil { refresh() }
    }

    private func checkAccess() {
        guard !restarting else { return }
        let trusted = AXIsProcessTrusted()
        if waitingForAccess && trusted {
            waitingForAccess = false
            restarting = true
            message = "Перезапуск PengRemote…"
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL,configuration:config) { app, _ in
                DispatchQueue.main.async {
                    if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                        NSApp.terminate(nil)
                    } else {
                        self.restarting = false
                        self.refresh()
                        if !self.permitted { self.message = "Перезапустите PengRemote вручную" }
                    }
                }
            }
            return
        }
        let access = trusted && CGPreflightPostEventAccess()
        if permitted != access { permitted = access }
    }

    func requestAccess() {
        guard !restarting, !requesting else { return }
        checkAccess()
        guard !restarting, !permitted else { return }
        waitingForAccess = true
        requesting = true
        // macOS ties the permission to the signature of a build. An entry left by another build looks
        // enabled but does not work, so remove it first. Always name the bundle: without it
        // tccutil would reset every app.
        let prompt = { [weak self] in
            DispatchQueue.main.async {
                self?.requesting = false
                // The system prompt is asynchronous. A false result does not mean denial.
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                if AXIsProcessTrustedWithOptions([key:true] as CFDictionary) { self?.checkAccess() }
            }
        }
        guard !AXIsProcessTrusted(), let bundle = Bundle.main.bundleIdentifier else { prompt(); return }
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath:"/usr/bin/tccutil")
        reset.arguments = ["reset","Accessibility",bundle]
        reset.terminationHandler = { _ in prompt() }
        do { try reset.run() } catch { prompt() }
    }

    static func makeQR(_ url: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by:CGAffineTransform(scaleX:8,y:8)),
              let cg = CIContext().createCGImage(image,from:image.extent) else { return nil }
        return NSImage(cgImage:cg,size:image.extent.size)
    }
}

struct RemotePanel: View {
    @ObservedObject var model: Controller
    @ObservedObject var updates: Updates
    @State private var copied = ""
    private var active: Bool { !model.address.isEmpty }
    private let amber = Color(red:1,green:0.73,blue:0.3)

    private func segment(_ title: String, url: String) -> some View {
        let selected = model.qrAddress == url
        return Button {
            if !selected {
                copied = ""
                model.selectQR(url)
            }
        } label: {
            Text(title).font(.callout.weight(.semibold))
                .foregroundStyle(selected ? amber : Color.secondary)
                .frame(maxWidth:.infinity).padding(.vertical,6)
                .background(.white.opacity(selected ? 0.14 : 0),in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(model.t("Показать QR · ") + title)
    }

    private func addressRow(_ url: String) -> some View {
        let label = model.t(url == model.address ? "IP-адрес" : "адрес Bonjour")
        let display = url.hasPrefix("http://") ? String(url.dropFirst(7)) : url
        return HStack(spacing:8) {
            Text(display).font(.system(size:12,design:.monospaced))
                .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
                .help(url)
            Button {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(url,forType:.string) { copied = url }
                DispatchQueue.main.asyncAfter(deadline:.now()+2) { if copied == url { copied = "" } }
            } label: { Image(systemName:copied == url ? "checkmark" : "doc.on.doc") }
            .buttonStyle(.plain)
            .foregroundStyle(copied == url ? amber : Color.secondary)
            .accessibilityLabel(model.t("Скопировать ") + label)
            .help(model.t("Скопировать ") + label)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:12) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:48,height:48)
                VStack(alignment:.leading,spacing:5) {
                    Text("PengRemote").font(.title2.bold())
                    HStack(alignment:.firstTextBaseline,spacing:6) {
                        Circle().fill(active ? Color.mint : amber).frame(width:7,height:7)
                        Text(model.t(model.message)).font(.callout).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Spacer()
                Text(Controller.version).font(.caption.monospaced()).foregroundStyle(.secondary)
                Button { model.openPreferences() } label: { Image(systemName:"gearshape") }
                    .help(model.t("Настройки")).accessibilityLabel(model.t("Настройки"))
                    .keyboardShortcut(",",modifiers:.command)
            }
            if model.choices.count > 1 {
                Picker(model.t("Сеть"),selection:$model.selected) {
                    Text(model.t("Выбрать")).tag(nil as LAN?)
                    ForEach(model.choices,id:\.self) { item in
                        Text("\(item.device) · \(item.ip)").tag(Optional(item))
                    }
                }.disabled(active || model.starting)
            }
            if active {
                HStack(spacing:16) {
                    if let image = model.qr {
                        Image(nsImage:image).interpolation(.none).resizable()
                            .frame(width:116,height:116).padding(14).background(.white,in:RoundedRectangle(cornerRadius:14))
                            .accessibilityLabel(model.t("QR-код адреса пульта"))
                    }
                    VStack(alignment:.leading,spacing:10) {
                        Text(model.qrAddress == model.address ? model.t("QR по IP") : model.t("QR Bonjour")).font(.headline)
                        if !model.pin.isEmpty {
                            Text(model.pin).font(.system(size:26,weight:.semibold,design:.monospaced))
                                .tracking(2).foregroundStyle(amber).textSelection(.enabled)
                            Button(model.t("Новый PIN")) { model.updatePIN(enabled:true) }
                                .help(model.t("Завершить все сеансы и создать новый PIN. Известные устройства подключатся снова."))
                        } else { Label(model.t("Без PIN"),systemImage:"lock.open").foregroundStyle(amber) }
                    }
                }
                VStack(spacing:8) {
                    if !model.localAddress.isEmpty {
                        HStack(spacing:3) {
                            segment("Bonjour",url:model.localAddress)
                            segment("IP",url:model.address)
                        }
                        .padding(3).background(.black.opacity(0.28),in:RoundedRectangle(cornerRadius:10))
                    }
                    addressRow(model.qrAddress)
                        .padding(.horizontal,10).padding(.vertical,9)
                        .background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:9))
                }
                VStack(alignment:.leading,spacing:6) {
                    Text(model.t("Устройства") + " · " + String(model.devices.count)).font(.headline)
                    if model.devices.isEmpty {
                        Text(model.t("Нет подключённых устройств")).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing:6) {
                                ForEach(model.devices) { device in
                                    HStack {
                                        Image(systemName:device.name == "iPad" ? "ipad" : device.name == "iPhone" ? "iphone" : "display")
                                        VStack(alignment:.leading) {
                                            Text("\(device.title ?? model.t(device.name)) · \(device.address)").font(.callout).lineLimit(1).help(device.address)
                                            Text(model.t("Активность") + " " + device.lastSeen.formatted(date:.omitted,time:.standard))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button(model.t("Отключить")) { model.disconnect(device) }.controlSize(.small)
                                            .help(model.t(device.trusted ? "Отключить и забыть. Для входа снова понадобится PIN" : "Завершить сеанс"))
                                    }.frame(height:36)
                                }
                            }
                        }.frame(height:CGFloat(min(2,model.devices.count)*42))
                    }
                }
            }
            Divider()
            if case .available(let version) = updates.outcome {
                HStack {
                    Label(model.t("Доступна версия") + " " + version,systemImage:"arrow.down.circle").foregroundStyle(amber)
                    Spacer()
                    Button(model.t("Обновить")) { updates.check() }.controlSize(.small).disabled(!updates.canCheck)
                }
            }
            if !model.permitted {
                Label(model.t("Нет доступа к управлению Mac"),systemImage:"hand.raised").foregroundStyle(amber)
                Text(model.t("Включите PengRemote в разделе «Универсальный доступ». После разрешения приложение перезапустится автоматически."))
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                Button(model.t("Запросить доступ")) { model.requestAccess() }
            }
            HStack {
                if model.permitted {
                    Button(active ? model.t("Остановить пульт") : model.t("Запустить пульт")) {
                        model.toggleServer()
                    }.disabled(model.starting || model.selected == nil)
                }
                Spacer()
                Button(model.t("Выйти")) { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(18).frame(width:364).fixedSize(horizontal:false,vertical:true).background(Color(red:0.08,green:0.085,blue:0.095))
        .preferredColorScheme(.dark)
        .onAppear { model.refresh() }
    }
}
