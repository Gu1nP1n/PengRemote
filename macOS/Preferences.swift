import SwiftUI
import ServiceManagement

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var status = SMAppService.mainApp.status
    @Published private(set) var failure: String?

    func refresh() {
        let current = SMAppService.mainApp.status
        if status != current {
            status = current
            failure = nil
        }
    }

    var registered: Bool { status == .enabled || status == .requiresApproval }

    func setEnabled(_ enabled: Bool) {
        refresh()
        guard registered != enabled else { failure = nil; return }
        failure = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refresh()
        } catch {
            refresh()
            failure = error.localizedDescription
        }
    }
}

struct PreferencesView: View {
    @ObservedObject var model: Controller
    @StateObject private var login = LoginItem()
    @State private var warning = false
    @State private var shortcutNotice: UUID?
    @State private var draft: String
    @State private var automatic: Bool

    init(model: Controller) {
        self.model = model
        let value = model.customSuffix
        _automatic = State(initialValue:value.isEmpty)
        _draft = State(initialValue:value.isEmpty ? Bonjour.computerSuffix : value)
    }

    private var suffix: String { automatic ? Bonjour.computerSuffix : draft }
    private var changed: Bool { (automatic ? "" : draft.lowercased()) != model.customSuffix }

    private func applyName(reset: Bool) {
        let before = model.customSuffix.isEmpty ? Bonjour.computerSuffix : model.customSuffix
        if reset {
            model.restoreRemoteDefaults()
            automatic = true
            draft = Bonjour.computerSuffix
            login.setEnabled(false)
        } else {
            model.saveSuffix(automatic ? "" : draft)
        }
        let after = model.customSuffix.isEmpty ? Bonjour.computerSuffix : model.customSuffix
        shortcutNotice = before != after ? UUID() : nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:52,height:52)
                VStack(alignment:.leading,spacing:3) {
                    Text("PengRemote").font(.title2.bold())
                    Text(model.t("Настройки Mac")).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Controller.version).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Picker(model.t("Язык приложения"),selection:$model.language) {
                Text("Русский").tag("ru")
                Text("English").tag("en")
            }.pickerStyle(.segmented).frame(width:410)
            // One column would not fit on the screen of a small MacBook.
            HStack(alignment:.top,spacing:16) {
                VStack(spacing:16) {
                    GroupBox {
                        VStack(alignment:.leading,spacing:9) {
                            HStack {
                                Text(model.t("Запускать при входе в macOS"))
                                Spacer()
                                Toggle(model.t("Запускать при входе в macOS"),isOn:Binding(
                                    get:{ login.registered },set:login.setEnabled
                                )).labelsHidden().toggleStyle(.switch)
                            }
                            Button(model.t("Настройки автозапуска")) { SMAppService.openSystemSettingsLoginItems() }
                                .controlSize(.small)
                            if let failure = login.failure {
                                Text(failure).foregroundStyle(.red)
                            }
                            Divider()
                            HStack {
                                Text(model.t("Защита PIN"))
                                Spacer()
                                Toggle(model.t("Защита PIN"),isOn:Binding(get:{ model.pinProtected },set:{ enabled in
                                    if enabled { model.updatePIN(enabled:true) } else { warning = true }
                                })).labelsHidden().toggleStyle(.switch).disabled(model.address.isEmpty)
                            }
                            Text(model.t("Только для доверенной сети. HTTP без шифрования."))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }.padding(9)
                    }
                    GroupBox {
                        VStack(alignment:.leading,spacing:9) {
                            HStack {
                                Text(model.t("Если громкость недоступна, управлять стрелками"))
                                Spacer()
                                Toggle(model.t("Если громкость недоступна, управлять стрелками"),isOn:$model.volumeArrows)
                                    .labelsHidden().toggleStyle(.switch)
                            }
                            Text(model.t(model.volumeArrows
                                ? "При звуке через HDMI громкость часто меняет только телевизор. Тогда пульт нажимает ↑, ↓ и M в активной программе."
                                : "При звуке через HDMI пульт сообщит, что громкость регулируется на телевизоре."))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }.padding(9)
                    }
                    UpdatesView(model:model,updates:model.updates)
                }.frame(width:410)
                VStack(spacing:16) {
                    GroupBox {
                        VStack(alignment:.leading,spacing:10) {
                            Label(model.t("Имя пульта в сети"),systemImage:"network").font(.headline)
                            Toggle(model.t("Использовать имя Mac"),isOn:$automatic)
                            if !automatic {
                                TextField(model.t("Например, Office2"),text:$draft).textFieldStyle(.roundedBorder)
                                Text(model.t("От 1 до 32 символов. Только A–Z, a–z и 0–9."))
                                    .font(.caption).foregroundStyle(Bonjour.valid(draft) ? Color.secondary : Color.orange)
                            }
                            if Bonjour.valid(suffix) {
                                Text("pengremote-\(suffix.lowercased()).local:8765")
                                    .font(.callout.monospaced()).textSelection(.enabled)
                            }
                            if shortcutNotice != nil {
                                Label(model.t("Обновите ярлык на экране «Домой»"),systemImage:"arrow.triangle.2.circlepath")
                                    .foregroundStyle(.orange)
                            } else {
                                Text(model.t("Имя видно в локальной сети. Если оно занято, добавится номер."))
                                    .foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(9)
                    }
                    if !model.trusted.isEmpty {
                        GroupBox {
                            VStack(alignment:.leading,spacing:8) {
                                Label(model.t("Известные устройства"),systemImage:"iphone").font(.headline)
                                ScrollView {
                                    VStack(spacing:6) {
                                        ForEach(model.trusted) { device in
                                            HStack {
                                                VStack(alignment:.leading) {
                                                    Text(device.title ?? model.t(device.name)).lineLimit(1)
                                                    Text(model.t("Последний вход") + " " + device.lastSeen.formatted(date:.abbreviated,time:.shortened))
                                                        .font(.caption).foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Button(model.t("Забыть")) { model.forget(device) }.controlSize(.small)
                                            }.frame(height:36)
                                        }
                                    }
                                }.frame(height:CGFloat(min(3,model.trusted.count)*42))
                                Text(model.t("Эти устройства подключаются без PIN.")).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(9)
                        }
                    }
                }.frame(width:410)
            }
            HStack {
                Button(model.t("Сбросить")) { applyName(reset:true) }
                .help(model.t("Вернуть имя Mac, включить PIN и выключить автозапуск"))
                Spacer()
                Button(model.t("Сохранить имя")) { applyName(reset:false) }
                    .disabled(!changed || !Bonjour.valid(suffix)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width:880).fixedSize(horizontal:false,vertical:true)
        .background(Color(nsColor:.windowBackgroundColor))
        .task(id:shortcutNotice) {
            guard let notice = shortcutNotice else { return }
            try? await Task.sleep(nanoseconds:3_000_000_000)
            if !Task.isCancelled && shortcutNotice == notice { shortcutNotice = nil }
        }
        .alert(model.t("Выключить PIN?"),isPresented:$warning) {
            Button(model.t("Отмена"),role:.cancel) {}
            Button(model.t("Выключить PIN"),role:.destructive) { model.updatePIN(enabled:false) }
        } message: {
            Text(model.t("Любое устройство в этой подсети сможет управлять клавиатурой и мышью Mac. Текущие сеансы завершатся. При следующем запуске PIN снова включится."))
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}
