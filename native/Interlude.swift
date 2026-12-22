import AppKit
import SwiftUI
import UserNotifications

// Avoid new SDK State macro lookup: use the existing property-wrapper type explicitly.
typealias ViewState<Value> = SwiftUI.State<Value>

@_silgen_name("interlude_call") private func interlude_call(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
@_silgen_name("interlude_free") private func interlude_free(_ response: UnsafeMutablePointer<CChar>)

struct GlassSurface: View {
    let level: Double
    var dark: Bool = false
    private var material: Material {
        switch min(4, max(0, Int(level.rounded()) / 2)) {
        case 0: return .ultraThinMaterial
        case 1: return .thinMaterial
        case 2: return .regularMaterial
        case 3: return .thickMaterial
        default: return .ultraThickMaterial
        }
    }
    var body: some View {
        Rectangle().fill(material)
            .overlay(Color(nsColor: .windowBackgroundColor).opacity(Int(level.rounded()) % 2 == 1 ? 0.10 : 0))
            .overlay { if dark { NightGlassTint(level: level) } }
    }
}

struct Skin: Identifiable {
    let id: String
    let name: String
    let color: Color
    static let all: [Skin] = [
        Skin(id: "moss", name: "霧綠", color: Color(red: 0.16, green: 0.42, blue: 0.33)),
        Skin(id: "ocean", name: "海藍", color: Color(red: 0.20, green: 0.44, blue: 0.60)),
        Skin(id: "apricot", name: "暖杏", color: Color(red: 0.67, green: 0.42, blue: 0.24)),
        Skin(id: "rose", name: "玫瑰", color: Color(red: 0.65, green: 0.37, blue: 0.46)),
        Skin(id: "lavender", name: "薰衣草", color: Color(red: 0.47, green: 0.39, blue: 0.64)),
        Skin(id: "night", name: "深夜", color: Color(red: 0.39, green: 0.45, blue: 0.60))
    ]
}

struct FocusRecord: Identifiable {
    let id: String
    let task: String
    let started: Date
    let ended: Date
    let seconds: Int
    let target: Int
    let status: String
    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String else { return nil }
        self.id = id
        task = raw["task"] as? String ?? ""
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ key: String) -> Date {
            guard let text = raw[key] as? String else { return Date(timeIntervalSince1970: 0) }
            if let date = parser.date(from: text) { return date }
            return ISO8601DateFormatter().date(from: text) ?? Date(timeIntervalSince1970: 0)
        }
        started = date("started_at")
        ended = date("ended_at")
        seconds = (raw["active_seconds"] as? NSNumber)?.intValue ?? 0
        target = (raw["target_seconds"] as? NSNumber)?.intValue ?? 0
        status = raw["status"] as? String ?? "interrupted"
    }
}

final class InterludeModel: ObservableObject {
    @Published var language: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "zh-Hans") ?? .simplified {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "interfaceLanguage")
            onLanguageChange?()
        }
    }
    var onLanguageChange: (() -> Void)?
    func tr(_ key: String, _ args: String...) -> String {
        AppText.render(key, language: language, arguments: args)
    }
    func message(_ raw: String) -> String { AppText.translateMessage(raw, language: language) }
    let sounds = ReminderSounds()
    let focusMusic = FocusMusic()
    @Published var backupPending = false
    @Published var backupUploadStates: [String: String] = [:]
    private let uploadQueue = DispatchQueue(label: "art.interlude.cloud-status", qos: .utility)
    private var lastUploadProbe = Date.distantPast
    private var uploadProbePending = false
    private var probedBackupIDs = ""
    var backups: [CloudBackupEntry] {
        (snapshot["backups"] as? [[String: Any]] ?? []).compactMap(CloudBackupEntry.init)
            .sorted { $0.created > $1.created }
    }
    var backupStatus: String { snapshot["backup_status"] as? String ?? "" }
    var recordPendingSave: Bool { snapshot["record_pending_save"] as? Bool ?? false }
    @Published var snapshot: [String: Any] = [:]
    @Published var errorMessage: String?
    @Published var infoMessage: String?
    @Published var glassLevel: Double = {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "glassLevel") as? Double ?? 0
        let value = defaults.integer(forKey: "glassScale") == 10 ? previous : (previous * 9 / 4).rounded()
        defaults.set(10, forKey: "glassScale")
        defaults.set(value, forKey: "glassLevel")
        return min(9, max(0, value))
    }() { didSet { UserDefaults.standard.set(glassLevel, forKey: "glassLevel") } }
    @Published var startingBreak = false
    @Published var restPromptID: String?
    @Published var minimalMode = false
    var onResize: (() -> Void)?
    func setMinimal(_ value: Bool) { minimalMode = value; onResize?() }
    @Published var selectedTab = 0
    @Published var task = ""
    @Published var notificationStatus = "未開啟"
    var onChange: (() -> Void)?
    var onShow: (() -> Void)?
    var onHide: (() -> Void)?
    private var ticker: Timer?
    private var previousStatus = ""
    private let bridgeQueue = DispatchQueue(label: "art.interlude.core", qos: .userInitiated)
    private var tickPending = false
    private var syncPending = false
    private var lastSync = Date.distantPast
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    var settings: [String: Any] { snapshot["settings"] as? [String: Any] ?? [:] }
    var timer: [String: Any] { snapshot["timer"] as? [String: Any] ?? [:] }
    var status: String { timer["status"] as? String ?? "idle" }
    var phase: String { timer["phase"] as? String ?? "focus" }
    var timerID: String { timer["id"] as? String ?? "" }
    var remaining: Int { (timer["remaining_seconds"] as? NSNumber)?.intValue ?? 1800 }
    var timeText: String { String(format: "%02d:%02d", remaining / 60, remaining % 60) }
    var theme: String { settings["theme"] as? String ?? "moss" }
    var skin: Skin { Skin.all.first { $0.id == theme } ?? Skin.all[0] }
    var records: [FocusRecord] {
        (snapshot["sessions"] as? [[String: Any]] ?? []).compactMap(FocusRecord.init).sorted { $0.started > $1.started }
    }
    var syncStatus: String {
        if let text = snapshot["sync_status"] as? String { return text }
        return "僅本機儲存"
    }
    init() {
        call("snapshot")
        task = timer["task"] as? String ?? ""
    }
    func beginTicking() {
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        if let ticker { RunLoop.main.add(ticker, forMode: .common) }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            if let self { self.focusMusic.update(phase: self.phase, status: "paused", sessionID: self.timerID) }
            self?.call("suspend")
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.call("snapshot")
            self?.infoMessage = "已喚醒，專注暫停；準備好後點選繼續。"
        }
        refreshNotificationStatus()
    }
    private func tick() {
        guard !tickPending else { return }
        tickPending = true
        call("tick", quiet: true) { [weak self] _ in
            guard let self else { return }
            self.tickPending = false
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let last = (self.snapshot["last_backup_at"] as? String).flatMap { parser.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            let due = last.map { Date().timeIntervalSince($0) >= 1800 } ?? true
            if due, Date().timeIntervalSince(self.lastSync) >= 60,
               let folder = self.settings["sync_folder"] as? String, !folder.isEmpty {
                self.backup(force: false)
            }
        }
    }
    func sync(_ fields: [String: Any] = [:]) {
        guard !syncPending, !backupPending else { return }
        if fields.isEmpty { backup(force: true); return }
        syncPending = true
        call("sync", fields) { [weak self] response in
            guard let self else { return }
            self.syncPending = false
            if response["error"] == nil { self.backup(force: true) }
        }
    }
    func backup(force: Bool) {
        guard !backupPending, !syncPending else { return }
        guard let folder = settings["sync_folder"] as? String, !folder.isEmpty else { return }
        backupPending = true
        lastSync = Date()
        call("backup", ["force": force]) { [weak self] response in
            guard let self else { return }
            self.backupPending = false
            self.refreshUploadStates(force: true)
        }
    }
    func refreshBackupInventory() {
        guard let folder = settings["sync_folder"] as? String, !folder.isEmpty else { return }
        call("backup_status", quiet: true) { [weak self] _ in self?.refreshUploadStates(force: true) }
    }
    func refreshUploadStates(force: Bool = false) {
        guard !uploadProbePending else { return }
        let entries = Array(backups.prefix(5))
        let ids = entries.map(\.id).joined(separator: ",")
        guard force || ids != probedBackupIDs || Date().timeIntervalSince(lastUploadProbe) >= 30 else { return }
        probedBackupIDs = ids
        lastUploadProbe = Date()
        uploadProbePending = true
        uploadQueue.async { [weak self] in
            let states = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0.uploadState()) })
            DispatchQueue.main.async {
                guard let self else { return }
                self.uploadProbePending = false
                if Array(self.backups.prefix(5)).map(\.id).joined(separator: ",") == ids {
                    self.backupUploadStates = states
                }
            }
        }
    }
    func revealBackupFolder() {
        guard let folder = settings["sync_folder"] as? String else { return }
        let root = URL(fileURLWithPath: folder)
        let backups = root.appendingPathComponent("Interlude-backups")
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: backups.path) ? backups : root)
    }
    @discardableResult func call(_ command: String, _ fields: [String: Any] = [:], quiet: Bool = false, completion: (([String: Any]) -> Void)? = nil) -> [String: Any] {
        var request = fields
        request["cmd"] = command
        guard let data = try? JSONSerialization.data(withJSONObject: request), let text = String(data: data, encoding: .utf8) else { return [:] }
        bridgeQueue.async { [weak self] in
        let response: [String: Any] = text.withCString { pointer in
            guard let result = interlude_call(pointer) else { return ["error": "無法讀取本地紀錄。"] }
            defer { interlude_free(result) }
            guard let bytes = String(cString: result).data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return ["error": "紀錄響應格式不正確。"] }
            return json
        }
        DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.apply(response, quiet: quiet)
        completion?(response)
        }
        }
        return [:]
    }
    private func apply(_ response: [String: Any], quiet: Bool) {
        let initialSnapshot = snapshot.isEmpty
        let wasPendingSave = recordPendingSave
        if response["timer"] != nil {
            if snapshot.isEmpty || (response["timer"] as? [String: Any])?["id"] as? String != timerID {
                task = (response["timer"] as? [String: Any])?["task"] as? String ?? ""
            }
            snapshot = response
        }
        if let error = response["error"] as? String, !error.isEmpty { errorMessage = error }
        else if !quiet { errorMessage = nil }
        if wasPendingSave && !recordPendingSave && response["error"] == nil { errorMessage = nil }
        focusMusic.update(phase: phase, status: status, sessionID: timerID)
        let event = response["event"] as? String ?? ""
        if event == "focus_completed" || event == "break_completed" {
            postNotification(isBreak: event == "break_completed")
            if let folder = settings["sync_folder"] as? String, !folder.isEmpty { backup(force: false) }
        } else if status == "awaiting_ack", previousStatus == "running", event.isEmpty {
            postNotification(isBreak: phase == "break")
        }
        if status == "awaiting_ack", phase == "focus",
           event == "focus_completed" || initialSnapshot || previousStatus == "running" {
            restPromptID = timerID
            selectedTab = 0
            setMinimal(false)
            onShow?()
        } else if status != "awaiting_ack" || phase != "focus" {
            restPromptID = nil
        }
        previousStatus = status
        refreshUploadStates()
        onChange?()
    }
    func shutdown() {
        focusMusic.stop()
        ticker?.invalidate()
        bridgeQueue.sync {
            "{\"cmd\":\"suspend\"}".withCString { pointer in
                if let response = interlude_call(pointer) { interlude_free(response) }
            }
        }
    }
    func startQuickBreak() {
        guard !startingBreak else { return }
        startingBreak = true
        call("start_break", ["expected_id": timerID]) { [weak self] response in
            guard let self else { return }
            self.startingBreak = false
            if response["error"] == nil { self.selectedTab = 0 }
            else { self.setMinimal(false); self.onShow?() }
        }
    }
    func takeBreak() {
        guard !startingBreak else { return }
        startingBreak = true
        let expected = restPromptID ?? timerID
        call("take_break", ["expected_id": expected]) { [weak self] _ in self?.startingBreak = false }
    }
    func primaryAction() {
        switch status {
        case "running": call("pause")
        case "paused": call("resume")
        case "awaiting_ack", "completed":
            if phase == "focus" { takeBreak() }
            else { call("ack", ["expected_id": timerID, "next_task": task]) }
        default: call("start", ["task": task.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
    }
    var actionLabel: String {
        switch status {
        case "running": return "暫停"
        case "paused": return "繼續"
        case "awaiting_ack", "completed": return phase == "focus" ? "開始休息" : (settings["auto_next"] as? Bool == true ? "開始下一輪" : "確認休息結束")
        default: return phase == "break" ? "開始休息" : "開始專注"
        }
    }
    var actionIcon: String { status == "running" ? "pause.fill" : status == "awaiting_ack" ? "checkmark" : "play.fill" }
    func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral: self?.notificationStatus = "已開啟"
                case .denied: self?.notificationStatus = "系統已關閉"
                default: self?.notificationStatus = "未開啟"
                }
            }
        }
    }
    func enableNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            DispatchQueue.main.async {
                if let error { self?.errorMessage = "系統尚未允許通知，請在系統設定中開啟。\n\(error.localizedDescription)" }
                self?.refreshNotificationStatus()
            }
        }
    }
    private func postNotification(isBreak: Bool) {
        let content = UNMutableNotificationContent()
        content.title = tr(isBreak ? "休息結束，回到自己的節奏。" : "這一輪結束了，起身走兩步。")
        content.body = tr(isBreak ? "準備好後，開始下一輪專注。" : (recordPendingSave ? "本輪已完成，紀錄等待儲存。" : "本輪專注已紀錄。離開螢幕片刻，活動一下肩頸。"))
        sounds.playCompletion(isBreak: isBreak, timerID: timerID)
        content.sound = nil
        content.categoryIdentifier = "INTERLUDE_COMPLETE"
        content.userInfo = ["timer_id": timerID]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { [weak self] error in
            if let error { DispatchQueue.main.async {
                self?.errorMessage = "系統通知未送達，已開啟計時視窗。請檢查通知許可權。\n\(error.localizedDescription)"
                self?.setMinimal(false)
                self?.onShow?()
            } }
        }
    }
    func export(_ format: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "interlude-\(Date().formatted(.iso8601.year().month().day())) .\(format)".replacingOccurrences(of: " .", with: ".")
        panel.title = tr("匯出專注紀錄")
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            call("export", ["path": url.path, "format": format]) { [weak self] response in
                if response["error"] == nil { self?.infoMessage = "紀錄已匯出至 \(url.lastPathComponent)" }
            }
        }
    }
    func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = tr("選擇同步資料夾")
        panel.message = tr("可選擇 iCloud Drive 中的資料夾，或其他已同步到本機的資料夾。")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { sync(["folder": url.path]) }
    }
}

// A borderless NSHostingView consumes mouse events, so expose a native title drag region.
private class PanelDragView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard window is InterludePanel else { return }
        window?.performDrag(with: event)
    }
}
struct PanelDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { PanelDragView() }
    func updateNSView(_ nsView: NSView, context: Context) { }
}

private final class MinimalDragView: PanelDragView {
    var model: InterludeModel?
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let entries: [(String, Selector)] = [
            ("恢復完整介面", #selector(restore)),
            ("休息 5 分鐘", #selector(quickBreak)),
            (model?.actionLabel ?? "開始專注", #selector(toggle)),
            ("收起視窗", #selector(hide)),
            ("退出 Interlude", #selector(quit))
        ]
        for (title, selector) in entries {
            let item = NSMenuItem(title: model?.tr(title) ?? title, action: selector, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func quickBreak() { model?.startQuickBreak() }
    @objc private func restore() { model?.setMinimal(false) }
    @objc private func toggle() { model?.primaryAction() }
    @objc private func hide() { model?.onHide?() }
    @objc private func quit() { NSApp.terminate(nil) }
}
private struct MinimalDragRegion: NSViewRepresentable {
    let model: InterludeModel
    func makeNSView(context: Context) -> MinimalDragView {
        let view = MinimalDragView(); view.model = model; return view
    }
    func updateNSView(_ nsView: MinimalDragView, context: Context) { nsView.model = model }
}
private struct MinimalTimerView: View {
    @ObservedObject var model: InterludeModel
    var body: some View {
        FrostedDigits(value: model.timeText)
            .padding(.horizontal, 14).frame(width: 220, height: 96)
            .background(model.skin.color.opacity(0.07))
            .background { if model.theme == "night" { NightGlassTint(level: model.glassLevel) } }
            .background(Color(nsColor: .windowBackgroundColor).opacity(model.glassLevel / 9 * 0.42))
            .background(MinimalGlassBackdrop(dark: model.theme == "night"))
            .preferredColorScheme(model.theme == "night" ? .dark : .light)
            .overlay { MinimalDragRegion(model: model) }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(model.theme == "night" ? 0.12 : 0.28), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .help(model.tr("拖動移動 · 右鍵恢復完整介面"))
    }
}
struct InterludeRoot: View {
    @ObservedObject var model: InterludeModel
    var body: some View {
        Group {
            if model.restPromptID != nil { RestReminderView(model: model) }
            else if model.minimalMode { MinimalTimerView(model: model) }
            else { InterludeView(model: model) }
        }.environment(\.locale, model.language.locale)
    }
}

struct InterludeView: View {
    @ObservedObject var model: InterludeModel
    @ViewState<Bool> private var confirmStop = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Interlude").font(.system(size: 16, weight: .semibold))
                Text("時中").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                CompactActionsButton(model: model).frame(width: 26, height: 26)

            }.padding(.horizontal, 23).padding(.top, 23).padding(.bottom, 18)
            HStack(spacing: 12) {
                navigationIcon("Timer", label: "專注", tab: 0)
                navigationIcon("ChartHistogram", label: "紀錄", tab: 1)
            }.padding(.bottom, 2)
            Group {
                switch model.selectedTab {
                case 1: RecordsView(model: model)
                case 2: SettingsView(model: model)
                default: timerContent
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error = model.errorMessage {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.circle")
                    Text(model.message(error)).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { model.errorMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.font(.system(size: 11)).foregroundStyle(.red).padding(12).background(.red.opacity(0.06))
            }
            if model.selectedTab == 2, let info = model.infoMessage {
                HStack {
                    Text(model.message(info)).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { model.infoMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(12)
            }
            if model.selectedTab != 0 {
                HStack(spacing: 7) {
                    let today = model.records.filter { Calendar.current.isDateInToday($0.started) }
                    IconParkIcon(name: "Timer", size: 13)
                    Text(model.tr("今日 %@ 輪 · %@ 分鐘", String(today.filter { $0.status == "completed" }.count), String(today.reduce(0) { $0 + $1.seconds } / 60)))
                }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 23).padding(.vertical, 15)
            }
        }
        .frame(width: 370, height: 590)
        .onReceive(model.focusMusic.$playbackError) { error in
            if let error { model.errorMessage = error }
            else if model.errorMessage == "專注音樂無法播放，請重新開啟後重試。" { model.errorMessage = nil }
        }
        .overlay(alignment: .topLeading) {
            PanelDragRegion().frame(width: 258, height: 62).accessibilityLabel(model.tr("拖動視窗"))
        }
        .background(model.skin.color.opacity(model.theme == "night" ? 0.08 : 0.045))
        .background(GlassSurface(level: model.glassLevel, dark: model.theme == "night"))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .tint(model.skin.color)
        .preferredColorScheme(model.theme == "night" ? .dark : .light)
        .alert(model.tr("結束這一輪？"), isPresented: $confirmStop) {
            Button(model.tr("繼續專注"), role: .cancel) { }
            Button(model.tr("結束並保留紀錄"), role: .destructive) { model.call("stop") }
        } message: { Text(model.tr("已投入的時間會保留為中斷紀錄，不計入完成輪數。")) }
    }
    private func navigationIcon(_ name: String, label: String, tab: Int) -> some View {
        Button { model.selectedTab = tab } label: {
            IconParkIcon(name: name, size: 22)
                .foregroundStyle(model.selectedTab == tab ? model.skin.color : .secondary)
                .frame(width: 48, height: 36)
                .background(model.selectedTab == tab ? model.skin.color.opacity(0.12) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain).help(model.tr(label)).accessibilityLabel(model.tr(label))
            .accessibilityAddTraits(model.selectedTab == tab ? .isSelected : [])
    }
    private var timerContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            TextField(model.tr("這一輪，想做什麼？"), text: $model.task)
                .textFieldStyle(.plain).multilineTextAlignment(.center).font(.system(size: 14))
                .disabled(model.phase == "focus" && model.status != "idle").padding(.horizontal, 35)
            if model.phase == "break" && ["running", "paused"].contains(model.status) {
                Text(model.tr("休息")).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 20)
            }
            FocusTimerMusicArea(model: model, music: model.focusMusic)
                .padding(.top, 20)
            Button { model.primaryAction() } label: {
                Group {
                    if model.status == "awaiting_ack" {
                        Text(model.tr(model.actionLabel))
                    } else {
                        Label(model.tr(model.actionLabel), systemImage: model.actionIcon)
                    }
                }.font(.system(size: 18, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: 220, height: 39)
            }.buttonStyle(.borderedProminent).controlSize(.large)

            if model.status == "running" || model.status == "paused" {
                Button(model.tr("結束本輪…")) { confirmStop = true }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 12)
            }
            Spacer(minLength: 20)
            Text(model.tr("此時此刻，關注自己，就在此間。"))
                .font(.system(size: 10)).foregroundStyle(.tertiary).padding(.bottom, 22)
        }
    }
}

struct RecordsView: View {
    @ObservedObject var model: InterludeModel
    @ViewState<Date> private var day = Date()
    @ViewState<FocusRecord?> private var editingRecord = nil
    private var daily: [FocusRecord] { model.records.filter { Calendar.current.isDate($0.started, inSameDayAs: day) } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Button { day = Calendar.current.date(byAdding: .day, value: -1, to: day) ?? day } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    DatePicker(model.tr("日期"), selection: $day, displayedComponents: .date).labelsHidden().datePickerStyle(.field)
                    Spacer()
                    Button { day = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day } label: { Image(systemName: "chevron.right") }
                }.buttonStyle(.plain).font(.system(size: 11))
                HStack(spacing: 30) {
                    metric("\(daily.reduce(0) { $0 + $1.seconds } / 60)", "專注分鐘")
                    metric("\(daily.filter { $0.status == "completed" }.count)", "完成輪數")
                }
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(0..<7) { index in
                        let date = Calendar.current.date(byAdding: .day, value: index - 6, to: day) ?? day
                        let seconds = model.records.filter { Calendar.current.isDate($0.started, inSameDayAs: date) }.reduce(0) { $0 + $1.seconds }
                        VStack(spacing: 6) {
                            Text("\(seconds / 60)").font(.system(size: 8)).foregroundStyle(.secondary)
                            RoundedRectangle(cornerRadius: 4).fill(model.skin.color.opacity(index == 6 ? 0.85 : 0.3)).frame(height: max(3, min(65, CGFloat(seconds) / 180)))
                            Text(date.formatted(.dateTime.day().locale(model.language.locale))).font(.system(size: 9)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: 100, alignment: .bottom).padding(.bottom, 3).accessibilityLabel(model.tr("所選日期及前六天的專注分鐘數"))
                if daily.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "leaf").font(.system(size: 26, weight: .light))
                        Text(model.tr("暫無紀錄")).font(.system(size: 12))
                    }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 25)
                } else {
                    ForEach(daily) { record in
                        VStack(spacing: 9) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Button { editingRecord = record } label: {
                                        HStack(spacing: 6) {
                                            Text(record.task.isEmpty ? model.tr("未命名專注") : record.task)
                                                .font(.system(size: 13)).multilineTextAlignment(.leading)
                                            IconParkIcon(name: "Edit", size: 12).foregroundStyle(.tertiary)
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(model.tr("修改名稱"))
                                        .accessibilityLabel(model.tr("修改專注名稱：%@", record.task.isEmpty ? model.tr("未命名專注") : record.task))
                                    Text("\(record.started.formatted(.dateTime.hour().minute().locale(model.language.locale))) – \(record.ended.formatted(.dateTime.hour().minute().locale(model.language.locale)))")
                                        .font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 5) {
                                    Text(duration(record.seconds)).font(.system(size: 12)).monospacedDigit()
                                    Text(model.tr(record.status == "completed" ? "已完成" : "已中斷")).font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                            }
                            Divider().opacity(0.5)
                        }
                    }
                }

            }.padding(23)
        }.sheet(item: $editingRecord) { record in
            RenameRecordView(model: model, record: record)
        }
    }
    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.system(size: 34, weight: .light)).monospacedDigit()
            Text(model.tr(label)).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
    private func duration(_ seconds: Int) -> String { seconds >= 60 ? model.tr("%@ 分 %@ 秒", String(seconds / 60), String(seconds % 60)) : model.tr("%@ 秒", String(seconds)) }
}

struct SettingsView: View {
    @ObservedObject var model: InterludeModel
    @ViewState<Int> private var focusMinutes = 30
    @ViewState<Int> private var breakMinutes = 5
    @ViewState<Bool> private var autoNext = false
    @ViewState<String> private var theme = "moss"
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(model.tr("自己的節奏")).font(.system(size: 19, weight: .medium))
                Picker(model.tr("介面語言"), selection: $model.language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.selfDisplayName).tag(language)
                    }
                }.pickerStyle(.menu)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(model.tr("專注")); Spacer()
                        TextField(model.tr("分鐘"), value: $focusMinutes, formatter: numberFormatter).frame(width: 54).textFieldStyle(.roundedBorder)
                        Text(model.tr("分鐘")).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        ForEach([25, 30, 45, 60], id: \.self) { value in
                            Button("\(value)") { focusMinutes = value }.frame(maxWidth: .infinity)
                        }
                    }.controlSize(.regular)
                    HStack {
                        Text(model.tr("休息")); Spacer()
                        TextField(model.tr("分鐘"), value: $breakMinutes, formatter: numberFormatter).frame(width: 54).textFieldStyle(.roundedBorder)
                        Text(model.tr("分鐘")).foregroundStyle(.secondary)
                    }

                }
                Toggle(model.tr("休息結束後，確認即開始下一輪"), isOn: $autoNext).toggleStyle(.switch).controlSize(.regular)
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.tr("顏色皮膚"))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                        ForEach(Skin.all) { skin in
                            Button {
                                theme = skin.id
                                model.call("settings", ["theme": theme])
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(skin.color).frame(width: 9, height: 9)
                                    Text(model.tr(skin.name)).font(.system(size: 12))
                                    if theme == skin.id { Image(systemName: "checkmark").font(.system(size: 8)) }
                                }.frame(maxWidth: .infinity).padding(.vertical, 8)
                            }.buttonStyle(.bordered)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(model.tr("毛玻璃"))
                        Spacer()
                        Text("\(Int(model.glassLevel.rounded()) + 1) / 10")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Slider(value: $model.glassLevel, in: 0...9, step: 1)
                        .accessibilityLabel(model.tr("毛玻璃程度"))
                    HStack {
                        Text(model.tr("通透")); Spacer(); Text(model.tr("柔霧"))
                    }.font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button(model.tr("儲存節奏")) {
                    guard (1...180).contains(focusMinutes), (1...60).contains(breakMinutes) else {
                        model.errorMessage = "專注請輸入 1–180 分鐘，休息請輸入 1–60 分鐘。"; return
                    }
                    model.call("settings", ["focus_minutes": focusMinutes, "break_minutes": breakMinutes, "auto_next": autoNext, "theme": theme]) { response in
                        if response["error"] == nil { model.infoMessage = "節奏已儲存，下一輪生效。" }
                    }
                }.buttonStyle(.borderedProminent)
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.tr("系統通知"))
                        Text(model.tr(model.notificationStatus)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.notificationStatus == "系統已關閉" {
                        Button(model.tr("系統設定")) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
                    } else {
                        Button(model.tr("開啟提醒")) { model.enableNotifications() }
                    }
                }.controlSize(.regular)
                FocusMusicSettingsView(model: model, music: model.focusMusic)
                Divider()
                ReminderSoundSettingsView(model: model, sounds: model.sounds)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.tr("匯出與備份"))
                    HStack {
                        Button(model.tr("匯出 CSV")) { model.export("csv") }
                        Button(model.tr("JSON 備份")) { model.export("json") }
                    }.controlSize(.regular)
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.tr("紀錄與同步"))
                    Text(model.message(model.syncStatus)).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                    if let folder = model.settings["sync_folder"] as? String, !folder.isEmpty {
                        Text(folder).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(2).textSelection(.enabled)
                    }
                    HStack {
                        Button(model.tr("選擇同步資料夾…")) { model.chooseSyncFolder() }
                    }.controlSize(.regular)
                }
                CloudBackupHistoryView(model: model)
            }.font(.system(size: 14)).padding(23)
        }.onAppear {
            model.refreshNotificationStatus()
            focusMinutes = (model.settings["focus_minutes"] as? NSNumber)?.intValue ?? 30
            breakMinutes = (model.settings["break_minutes"] as? NSNumber)?.intValue ?? 5
            autoNext = model.settings["auto_next"] as? Bool ?? false
            theme = model.theme
        }
    }
    private var numberFormatter: NumberFormatter {
        let formatter = NumberFormatter(); formatter.numberStyle = .none; formatter.allowsFloats = false; return formatter
    }
}

final class InterludePanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = InterludeModel()
    var statusItem: NSStatusItem!
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(activateWindow)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        model.onChange = { [weak self] in self?.updateStatus() }
        model.onShow = { [weak self] in self?.showWindow() }
        model.onResize = { [weak self] in self?.resizeWindow() }
        model.onHide = { [weak self] in
            self?.window?.orderOut(nil)
        }
        UNUserNotificationCenter.current().delegate = self
        configureNotificationActions()
        model.onLanguageChange = { [weak self] in
            self?.configureNotificationActions()
            self?.updateStatus()
        }
        model.beginTicking()
        updateStatus()
        showWindow()
    }
    private func configureNotificationActions() {
        let confirm = UNNotificationAction(identifier: "ACK", title: model.tr("確認，繼續自己的節奏"), options: [.foreground])
        let open = UNNotificationAction(identifier: "OPEN", title: model.tr("檢視紀錄"), options: [.foreground])
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: "INTERLUDE_COMPLETE", actions: [confirm, open], intentIdentifiers: [])])
    }
    func applicationDidBecomeActive(_ notification: Notification) { model.refreshNotificationStatus() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    func applicationWillTerminate(_ notification: Notification) { model.shutdown() }
    func updateStatus() {
        statusItem.button?.title = model.timeText
        statusItem.button?.toolTip = model.tr("Interlude · 時中 — %@", model.tr(model.status == "running" ? "正在專注" : "點選開啟"))
    }
    @objc func activateWindow() { showWindow() }
    func resizeWindow() {
        guard let window else { return }
        let old = window.frame
        let size = model.minimalMode ? NSSize(width: 220, height: 96) : NSSize(width: 370, height: 590)
        let frame = NSRect(x: old.minX, y: old.maxY - size.height, width: size.width, height: size.height)
        window.setFrame(frame, display: true, animate: false)
    }
    func showWindow() {
        if window == nil {
            let newWindow = InterludePanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 590), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
            newWindow.title = "Interlude · 時中"
            newWindow.titleVisibility = .hidden
            newWindow.titlebarAppearsTransparent = true
            newWindow.standardWindowButton(.closeButton)?.isHidden = true
            newWindow.standardWindowButton(.miniaturizeButton)?.isHidden = true
            newWindow.standardWindowButton(.zoomButton)?.isHidden = true
            newWindow.isMovableByWindowBackground = true
            newWindow.hasShadow = true
            newWindow.acceptsMouseMovedEvents = true
            newWindow.isReleasedWhenClosed = false
            newWindow.isOpaque = false
            newWindow.backgroundColor = .clear
            newWindow.contentView = NSHostingView(rootView: InterludeRoot(model: model))
            newWindow.setContentSize(NSSize(width: 370, height: 590))
            newWindow.center()
            window = newWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { completionHandler(); return }
            self.model.setMinimal(false)
            if response.actionIdentifier == "ACK" {
                let expected = response.notification.request.content.userInfo["timer_id"] as? String ?? ""
                guard !expected.isEmpty, expected == self.model.timerID else {
                    self.model.restPromptID = nil
                    self.model.infoMessage = "這條提醒對應的專注已結束。"
                    self.showWindow(); completionHandler(); return
                }
                if self.model.phase == "focus" { self.model.takeBreak() }
                else { self.model.call("ack", ["expected_id": expected, "next_task": self.model.task]) }
                self.model.selectedTab = 0
            } else {
                self.model.restPromptID = nil
                self.model.selectedTab = 1
            }
            self.showWindow()
            completionHandler()
        }
    }
}

@main enum InterludeMain {
    static func main() {
        if CommandLine.arguments.contains("--cli") {
            while let line = readLine() {
                line.withCString { pointer in
                    if let response = interlude_call(pointer) { print(String(cString: response)); interlude_free(response) }
                }
                fflush(stdout)
            }
            return
        }
        if CommandLine.arguments.contains("--smoke") {
            let request = "{\"cmd\":\"snapshot\"}"
            request.withCString { pointer in
                if let response = interlude_call(pointer) { print(String(cString: response)); interlude_free(response) }
            }
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
