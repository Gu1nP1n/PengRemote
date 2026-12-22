import SwiftUI
import Sparkle

// Sparkle verifies the EdDSA signature of every update before installing it.
@MainActor
final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    enum Outcome: Equatable { case none, current, available(String), incompatible, failed }

    @Published private(set) var outcome = Outcome.none
    @Published private(set) var lastCheck: Date?
    @Published private(set) var canCheck = false
    @Published var checksAutomatically = false {
        didSet { if updater.automaticallyChecksForUpdates != checksAutomatically { updater.automaticallyChecksForUpdates = checksAutomatically } }
    }
    @Published var installsAutomatically = false {
        didSet { if updater.automaticallyDownloadsUpdates != installsAutomatically { updater.automaticallyDownloadsUpdates = installsAutomatically } }
    }
    private var controller: SPUStandardUpdaterController!
    private var updater: SPUUpdater { controller.updater }

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater:false,updaterDelegate:self,userDriverDelegate:self)
    }

    func start() {
        controller.startUpdater()
        updater.publisher(for:\.canCheckForUpdates).assign(to:&$canCheck)
        refresh()
    }

    // Sparkle may change these values from its own dialogs.
    func refresh() {
        if checksAutomatically != updater.automaticallyChecksForUpdates { checksAutomatically = updater.automaticallyChecksForUpdates }
        if installsAutomatically != updater.automaticallyDownloadsUpdates { installsAutomatically = updater.automaticallyDownloadsUpdates }
        lastCheck = updater.lastUpdateCheckDate
    }

    func check() {
        NSApp.activate(ignoringOtherApps:true)
        updater.checkForUpdates()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        outcome = .available(item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        let reason = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        let suitable: [SPUNoUpdateFoundReason] = [.unknown,.onLatestVersion,.onNewerThanLatestVersion]
        outcome = reason == nil || suitable.contains { $0.rawValue == reason } ? .current : .incompatible
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if let error = error as NSError?, ![Int(SUError.noUpdateError.rawValue),Int(SUError.installationCanceledError.rawValue)].contains(error.code) {
            outcome = .failed
        }
        refresh()
    }

    // The menu bar panel announces scheduled updates, so no window appears over a film.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }
}

struct UpdatesView: View {
    @ObservedObject var model: Controller
    @ObservedObject var updates: Updates

    private var status: String {
        switch updates.outcome {
        case .available(let version): return model.t("Доступна версия") + " " + version
        case .current: return model.t("Установлена последняя версия")
        case .incompatible: return model.t("Новая версия не поддерживает этот Mac")
        case .failed: return model.t("Не удалось проверить обновления")
        case .none: return ""
        }
    }

    private var checked: String {
        guard let date = updates.lastCheck else { return model.t("Проверок ещё не было") }
        return model.t("Последняя проверка") + ": " + date.formatted(
            Date.FormatStyle(date:.abbreviated,time:.shortened,locale:Locale(identifier:model.language)))
    }

    var body: some View {
        GroupBox {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Label(model.t("Обновления"),systemImage:"arrow.down.circle").font(.headline)
                    Spacer()
                    Button(model.t("Проверить обновления")) { updates.check() }
                        .controlSize(.small).disabled(!updates.canCheck)
                }
                Text(model.t("Версия") + " " + Controller.version + (status.isEmpty ? "" : " · " + status))
                Text(checked).font(.caption).foregroundStyle(.secondary)
                Divider()
                row("Проверять раз в сутки",isOn:$updates.checksAutomatically)
                row("Устанавливать автоматически",isOn:$updates.installsAutomatically)
                    .disabled(!updates.checksAutomatically)
                Text(model.t("Установка произойдёт при выходе из PengRemote и не прервёт управление."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(9)
        }
        .onAppear { updates.refresh() }
    }

    private func row(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(model.t(title))
            Spacer()
            Toggle(model.t(title),isOn:isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
