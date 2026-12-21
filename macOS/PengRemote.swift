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
final class Controller: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var choices = [LAN]()
    @Published var selected: LAN?
    @Published var address = ""
    @Published var pin = ""
    @Published var message = "Поиск домашней сети…"
    @Published var permitted = false
    @Published var starting = false
    @Published var qr: NSImage?
    @Published var devices = [RemoteDevice]()
    private var item: NSStatusItem?
    private let panel = NSPopover()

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
        refresh()
        if permitted && choices.count == 1 { start() }
        let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item = status
        status.button?.image = NSImage(systemSymbolName:"rectangle.and.hand.point.up.left",accessibilityDescription:"PengRemote")
            ?? NSImage(systemSymbolName:"cursorarrow",accessibilityDescription:"PengRemote")
        status.button?.target = self
        status.button?.action = #selector(togglePanel)
        panel.behavior = .transient
        panel.animates = false
        panel.contentViewController = NSHostingController(rootView:RemotePanel(model:self))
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
            if server != nil { stop() }
            if !restarting { message = "Настройка доступа" }
            return
        }
        let current = LAN.available()
        guard current != choices || current.isEmpty else { return }
        choices = current
        if let selected, current.contains(selected) { return }
        stop()
        selected = current.count == 1 ? current.first : nil
        message = current.isEmpty ? "Нет подключения к домашней сети" :
            current.count > 1 ? "Выберите домашнюю сеть" : "Адрес изменился. Запустите пульт."
    }

    func start() {
        guard permitted, let selected, choices.contains(selected), server == nil,
              let resources = Bundle.main.resourceURL else { return }
        pin = freshPIN()
        starting = true
        message = "Запуск…"
        do {
            let service = try Server(lan:selected,pin:pin,assets:resources)
            server = service
            service.state = { [weak self,weak service] result in
                DispatchQueue.main.async {
                    guard let self, let service, self.server === service else { return }
                    self.starting = false
                    switch result {
                    case .success(let host):
                        self.address = "http://" + host
                        self.qr = Self.makeQR(self.address)
                        self.message = "Пульт доступен"
                    case .failure:
                        self.stop()
                        self.message = "Проверьте сеть и порт 8765. Остановите старый пульт в Терминале."
                    }
                }
            }
            service.start()
        } catch {
            stop()
            message = "Ошибка запуска: \(error.localizedDescription)"
        }
    }

    func stop() {
        server?.stop()
        server = nil
        devices = []
        qr = nil
        address = ""
        pin = ""
        starting = false
        message = "Пульт остановлен"
    }
    func updatePIN(enabled: Bool) {
        let next = enabled ? freshPIN() : ""
        server?.reset(pin:next)
        devices = []
        pin = next
    }
    private var waitingForAccess = false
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
                        if self.permitted && self.choices.count == 1 { self.start() }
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
        guard !restarting else { return }
        panel.performClose(nil)
        waitingForAccess = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let trusted = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
        if trusted {
            checkAccess()
        } else if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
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
    @State private var warning = false
    @State private var copied = false
    private var active: Bool { !model.address.isEmpty }
    private let amber = Color(red:1,green:0.73,blue:0.3)

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:12) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:48,height:48)
                VStack(alignment:.leading,spacing:5) {
                    Text("PengRemote").font(.title2.bold())
                    HStack(alignment:.firstTextBaseline,spacing:6) {
                        Circle().fill(active ? Color.mint : amber).frame(width:7,height:7)
                        Text(model.message).font(.callout).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Spacer()
                Text("1.0.0").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if model.choices.count > 1 {
                Picker("Сеть",selection:$model.selected) {
                    Text("Выбрать").tag(nil as LAN?)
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
                            .accessibilityLabel("QR-код адреса пульта")
                    }
                    VStack(alignment:.leading,spacing:10) {
                        Text("Подключение").font(.headline)
                        Text("Наведите камеру iPhone или iPad на QR-код.").foregroundStyle(.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                        if !model.pin.isEmpty {
                            Text(model.pin).font(.system(size:26,weight:.semibold,design:.monospaced))
                                .tracking(2).foregroundStyle(amber).textSelection(.enabled)
                        } else { Label("Без PIN",systemImage:"lock.open").foregroundStyle(amber) }
                    }
                }
                HStack {
                    Text(model.address).font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(model.address,forType:.string)
                        DispatchQueue.main.asyncAfter(deadline:.now()+2) { copied = false }
                    } label: { Image(systemName:copied ? "checkmark" : "doc.on.doc") }
                    .help("Скопировать адрес без PIN")
                }.padding(10).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
                HStack {
                    Toggle("Защита PIN",isOn:Binding(get:{!model.pin.isEmpty},set:{ enabled in
                        if enabled { model.updatePIN(enabled:true) } else { warning = true }
                    })).toggleStyle(.switch).tint(amber)
                    Spacer()
                    Button("Новый PIN") { model.updatePIN(enabled:true) }
                        .help("Завершить все сеансы и создать новый PIN")
                }
                Text("Только для доверенной сети. HTTP без шифрования.").font(.caption).foregroundStyle(.secondary)
            }
            if active {
                VStack(alignment:.leading,spacing:6) {
                    Text("Устройства · \(model.devices.count)").font(.headline)
                    if model.devices.isEmpty {
                        Text("Нет подключённых устройств").foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing:6) {
                                ForEach(model.devices) { device in
                                    HStack {
                                        Image(systemName:device.name == "iPad" ? "ipad" : device.name == "iPhone" ? "iphone" : "display")
                                        VStack(alignment:.leading) {
                                            Text("\(device.name) · \(device.address)").font(.callout)
                                            Text("Активность \(device.lastSeen.formatted(date:.omitted,time:.standard))")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Отключить") { model.disconnect(device) }.controlSize(.small)
                                    }.frame(height:36)
                                }
                            }
                        }.frame(height:CGFloat(min(2,model.devices.count)*42))
                    }
                }
            }
            Divider()
            if !model.permitted {
                Label("Нет доступа к управлению Mac",systemImage:"hand.raised").foregroundStyle(amber)
                Text("Включите PengRemote в разделе «Универсальный доступ». После разрешения приложение перезапустится автоматически.")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                Button("Открыть настройки доступа") { model.requestAccess() }
            }
            HStack {
                if model.permitted {
                Button(active ? "Остановить пульт" : "Запустить пульт") {
                    if active { model.stop() } else { model.start() }
                }.disabled(model.starting || model.selected == nil)
                }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
        }
        .padding(18).frame(width:364).fixedSize(horizontal:false,vertical:true).background(Color(red:0.08,green:0.085,blue:0.095))
        .preferredColorScheme(.dark)
        .onAppear { model.refresh() }
        .alert("Выключить PIN?",isPresented:$warning) {
            Button("Отмена",role:.cancel) {}
            Button("Выключить PIN",role:.destructive) { model.updatePIN(enabled:false) }
        } message: {
            Text("Любое устройство в этой подсети сможет управлять клавиатурой и мышью Mac. Текущие сеансы завершатся. При следующем запуске PIN снова включится.")
        }
    }
}
