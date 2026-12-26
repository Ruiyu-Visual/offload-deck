import AppKit
import OSLog
import SwiftUI
import UserNotifications

enum ImportTiming {
    static func display(_ duration: Duration) -> String {
        let total = max(0, duration.components.seconds)
        return String(format: "%02lld:%02lld:%02lld", total / 3600, total / 60 % 60, total % 60)
    }
}

struct ImportCompletion {
    let result: ImportResult
    let elapsed: Duration
}

final class IngestModel: ObservableObject {
    @Published private(set) var cards: [CameraCard] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var scans = 0
    @Published private(set) var target: BackupTarget?
    @Published var project = UserDefaults.standard.string(forKey: "LastProject") ?? ""
    @Published var date = Date()
    @Published var camera = ""
    @Published var overrideCamera = false
    @Published var createCameraFolders = UserDefaults.standard.object(forKey: "CreateCameraFolders") as? Bool ?? true {
        didSet { UserDefaults.standard.set(createCameraFolders, forKey: "CreateCameraFolders") }
    }
    @Published private(set) var progress: ImportProgress? {
        didSet { onProgress?(progress) }
    }
    @Published private(set) var cancelling = false
    @Published private(set) var startedAt: ContinuousClock.Instant?
    @Published private(set) var completion: ImportCompletion?
    @Published private(set) var issue: String?

    var onDetection: ((CameraCard) -> Void)?
    var onCompletion: ((ImportCompletion) -> Void)?
    var onProgress: ((ImportProgress?) -> Void)?
    var card: CameraCard? { cards.first { $0.id == selectedID } }
    var running: Bool { control != nil }
    var folder: String {
        let name = project.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProjectNaming.folder(date: date, project: name.isEmpty ? "專案名稱" : name)
    }
    var canImport: Bool {
        guard !running, let card, target != nil,
              (try? ProjectNaming.checked(project, label: "專案名稱")) != nil else { return false }
        return !createCameraFolders || !(overrideCamera || card.hasUnknown) ||
            (try? ProjectNaming.checked(camera, label: "相機資料夾名稱")) != nil
    }

    private var control: ImportControl?
    private var pending: [String: UUID] = [:]
    private let scanner = DispatchQueue(label: "OffloadDeck.scan", qos: .userInitiated)
    private let worker = DispatchQueue(label: "OffloadDeck.copy", qos: .userInitiated)

    init() {
        if let data = UserDefaults.standard.data(forKey: "BackupTarget") {
            target = try? PropertyListDecoder().decode(BackupTarget.self, from: data)
        }
    }

    func scanMounted() {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsEjectableKey]
        let manualSources = cards.filter(\.manual)
        let manualPaths = Set(manualSources.map(\.id))
        let roots = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: [.skipHiddenVolumes]) ?? []
        for url in roots where !manualPaths.contains(url.standardizedFileURL.path) {
            scanVolume(url, keys: keys)
        }
        for source in manualSources {
            scan(source.root, manual: true, select: false)
        }
    }

    func scanVolume(_ url: URL, keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsEjectableKey]) {
        guard let values = try? url.resourceValues(forKeys: keys), values.volumeIsLocal != false,
              values.volumeIsRemovable == true || values.volumeIsEjectable == true || url.path.hasPrefix("/Volumes/") else { return }
        scan(url, manual: false, select: false)
    }

    func removeVolume(_ root: URL) {
        let path = root.standardizedFileURL.path
        for key in Array(pending.keys) where key == path || key.hasPrefix(path + "/") {
            pending.removeValue(forKey: key)
        }
        scans = pending.count
        cards.removeAll { $0.id == path || $0.id.hasPrefix(path + "/") }
        if !running && card == nil { select(cards.first?.id) }
    }

    func select(_ id: String?) {
        guard !running, id != selectedID else { return }
        selectedID = id
        camera = card?.suggestedCamera ?? ""
        overrideCamera = false
        issue = nil
    }

    func chooseSource() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.title = "選擇記憶卡或來源資料夾"
        panel.prompt = "掃描來源"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            scan(url, manual: true, select: true)
        }
    }

    func chooseTarget() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.title = "選擇備份硬碟或母資料夾"
        panel.prompt = "使用此位置"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = (try? target?.resolve()) ?? URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let selected = try BackupTarget(url)
            UserDefaults.standard.set(try PropertyListEncoder().encode(selected), forKey: "BackupTarget")
            target = selected
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    func begin() {
        guard canImport, let card, let target else { return }
        let job = ImportControl()
        let name = project
        let day = date
        let fallback = camera
        let override = overrideCamera
        let createCameraFolders = self.createCameraFolders
        let start = ContinuousClock.now
        UserDefaults.standard.set(name, forKey: "LastProject")
        issue = nil
        completion = nil
        control = job
        startedAt = start
        progress = ImportProgress(action: "正在準備匯入")
        worker.async { [self] in
            let outcome = Result {
                try Importer.run(card: card, target: target, project: name, date: day, fallback: fallback,
                                 override: override, createCameraFolders: createCameraFolders, control: job) { update in
                    DispatchQueue.main.async { self.progress = update }
                }
            }
            let elapsed = start.duration(to: .now)
            DispatchQueue.main.async {
                self.control = nil
                self.cancelling = false
                self.progress = nil
                self.startedAt = nil
                if self.card == nil { self.select(self.cards.first?.id) }
                switch outcome {
                case .success(let report):
                    let completed = ImportCompletion(result: report, elapsed: elapsed)
                    self.completion = completed
                    self.onCompletion?(completed)
                case .failure(is CancellationError):
                    self.issue = "已取消匯入。重新匯入時，已驗證且內容相同的檔案會自動略過。"
                case .failure(let error): self.issue = error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        guard let control else { return }
        cancelling = true
        control.cancel()
    }

    func openProject() {
        guard let result = completion?.result else { return }
        NSWorkspace.shared.activateFileViewerSelecting([result.project])
    }

    private func scan(_ url: URL, manual: Bool, select selectAfter: Bool) {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        let key = root.path
        if pending[key] != nil && !selectAfter { return }
        let token = UUID()
        pending[key] = token
        scans = pending.count
        scanner.async { [self] in
            let outcome = Result { try MediaScanner.scan(root, manual: manual) }
            DispatchQueue.main.async {
                guard self.pending[key] == token else { return }
                self.pending.removeValue(forKey: key)
                self.scans = self.pending.count
                switch outcome {
                case .success(let source?):
                    let isNew = !self.cards.contains { $0.id == source.id }
                    if let index = self.cards.firstIndex(where: { $0.id == source.id }) {
                        self.cards[index] = source
                    } else {
                        self.cards.append(source)
                    }
                    if self.card == nil || selectAfter {
                        self.select(source.id)
                    }
                    if isNew && !manual { self.onDetection?(source) }
                case .success(nil):
                    self.cards.removeAll { $0.id == key }
                    if self.card == nil { self.select(self.cards.first?.id) }
                    if selectAfter { self.issue = "找不到可匯入的照片或影片。請選擇記憶卡根目錄或素材資料夾。" }
                case .failure(let error):
                    let selectedSource = self.selectedID == key
                    self.cards.removeAll { $0.id == key }
                    if selectedSource { self.select(self.cards.first?.id) }
                    if selectAfter || selectedSource { self.issue = "讀取來源失敗。\(error.localizedDescription)" }
                }
            }
        }
    }
}

final class IngestDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let model = IngestModel()
    private let logger = Logger(subsystem: "studio.ruiyu.ingest", category: "CardDetection")
    private var window: NSWindow?
    private var item: NSStatusItem?
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "sdcard", accessibilityDescription: "Offload Deck")
        let menu = NSMenu()
        menu.addItem(withTitle: "開啟 Offload Deck", action: #selector(showWindow), keyEquivalent: "")
        menu.addItem(withTitle: "重新掃描記憶卡", action: #selector(rescan), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "結束 Offload Deck", action: #selector(quitApp), keyEquivalent: "q")
        for entry in menu.items where !entry.isSeparatorItem { entry.target = self }
        status.menu = menu
        item = status

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        model.onDetection = { [weak self] card in self?.notify(card) }
        model.onCompletion = { [weak self] completion in self?.notifyCompletion(completion) }
        model.onProgress = { [weak self] progress in self?.updateStatusItem(progress) }

        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            let observer = workspace.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                guard let self, let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                if event == NSWorkspace.didMountNotification {
                    self.model.scanVolume(url)
                } else if event == NSWorkspace.didUnmountNotification {
                    self.model.removeVolume(url)
                } else {
                    if let old = note.userInfo?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL {
                        self.model.removeVolume(old)
                    }
                    self.model.scanVolume(url)
                }
            }
            observers.append(observer)
        }
        showWindow()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        model.scanMounted()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.running else { return .terminateNow }
        showWindow()
        let alert = NSAlert()
        alert.messageText = "目前正在匯入"
        alert.informativeText = "請等匯入完成，或先在視窗中按「取消匯入」。"
        alert.runModal()
        return .terminateCancel
    }

    @objc private func rescan() {
        showWindow()
        model.scanMounted()
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    private func updateStatusItem(_ progress: ImportProgress?) {
        guard let item, let button = item.button else { return }
        if let progress {
            let title = progress.fraction.map { "\(min(99, Int($0 * 100)))%" } ?? "…"
            item.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeft
            button.title = title
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            button.toolTip = "\(progress.action) \(title)"
            button.setAccessibilityLabel("Offload Deck · \(progress.action) \(title)")
        } else {
            item.length = NSStatusItem.squareLength
            button.imagePosition = .imageOnly
            button.title = ""
            button.toolTip = "Offload Deck"
            button.setAccessibilityLabel("Offload Deck")
        }
    }

    @objc private func showWindow() {
        if window == nil {
            let view = IngestView(model: model)
            let host = NSHostingController(rootView: view)
            let panel = NSWindow(contentViewController: host)
            panel.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            panel.title = "Offload Deck"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.minSize = NSSize(width: 760, height: 595)
            panel.setContentSize(NSSize(width: 860, height: 660))
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func notify(_ card: CameraCard) {
        let cameras = card.detectedCameras.joined(separator: "、")
        logger.notice("Camera media detected. Models: \(cameras, privacy: .public), files: \(card.files.count)")
        let message = UNMutableNotificationContent()
        message.title = cameras.isEmpty ? "偵測到相機記憶卡" : "偵測到 \(cameras)"
        message.body = "\(card.name) · \(card.files.count) 個檔案。點一下開啟匯入。"
        message.userInfo = ["source": card.id]
        message.sound = .default
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .authorized, settings.alertSetting == .enabled {
                center.add(UNNotificationRequest(identifier: UUID().uuidString, content: message, trigger: nil)) { error in
                    if error != nil {
                        DispatchQueue.main.async { self?.present(card.id) }
                    } else {
                        self?.logger.notice("Card notification submitted")
                    }
                }
            } else {
                self?.logger.notice("Showing card in the app window because banners are unavailable")
                DispatchQueue.main.async { self?.present(card.id) }
            }
        }
    }

    private func notifyCompletion(_ completion: ImportCompletion) {
        let result = completion.result
        let elapsed = ImportTiming.display(completion.elapsed)
        let message = UNMutableNotificationContent()
        message.title = "匯入完成"
        message.subtitle = result.project.lastPathComponent
        message.body = "總耗時 \(elapsed) · 已複製 \(result.copied) 個 · 略過 \(result.duplicates) 個"
        message.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: message, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [logger] error in
            if let error {
                logger.notice("Completion notification unavailable: \(error.localizedDescription, privacy: .public)")
            } else {
                logger.notice("Completion notification submitted. Elapsed: \(elapsed, privacy: .public)")
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        let source = response.notification.request.content.userInfo["source"] as? String
        DispatchQueue.main.async { self.present(source) }
        completion()
    }

    private func present(_ source: String?) {
        if let source, model.cards.contains(where: { $0.id == source }) { model.select(source) }
        showWindow()
    }
}

@main
struct OffloadDeck {
    static func main() {
        let app = NSApplication.shared
        let delegate = IngestDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
