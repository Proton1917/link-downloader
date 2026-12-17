import AppKit
import Observation
import Sparkle
import UserNotifications

enum Page: String, CaseIterable, Identifiable {
    case create = "新建下载"
    case active = "正在下载"
    case completed = "已完成"
    case history = "下载历史"
    case accounts = "网盘账号"
    case settings = "设置"

    var id: Self { self }

    var icon: String {
        switch self {
        case .create: "plus.circle.fill"
        case .active: "arrow.down.circle"
        case .completed: "checkmark.circle"
        case .history: "clock.arrow.circlepath"
        case .accounts: "person.crop.circle"
        case .settings: "gearshape"
        }
    }
}

@MainActor @Observable
final class Model {
    static let shared = Model()
    let composer = Composer()
    var page: Page = .create
    var sidebarVisible = true
    var settings: Settings?
    var accounts: [Account] = []
    var captcha: Captcha?
    var downloads: [Download] = []
    var connected = false
    var connectionError: String?
    var issues: [String: String] = [:]
    var videoOnly: Bool { issues["pan"] != nil && issues["video"] == nil }
    var errorMessage: String?
    var busyTasks = Set<String>()
    var notifications = UserDefaults.standard.bool(forKey: "notifyOnDownload")
    private var retryDelay: Task<Void, Never>?
    private var updater: SPUStandardUpdaterController?

    var active: [Download] { downloads.filter(\.canCancel) }
    var completed: [Download] { downloads.filter(\.isComplete) }
    var totalSpeed: Int64 {
        downloads.reduce(0) { $0 + ($1.status == "running" ? $1.speed ?? 0 : 0) }
    }
    var updateTitle: String { updater == nil ? "查看 GitHub 发布页…" : "检查更新…" }

    func start() {
        let bundle = Bundle.main
        if ["SUFeedURL", "SUPublicEDKey"].allSatisfy({
            guard let value = bundle.object(forInfoDictionaryKey: $0) as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        Task { await listen() }
    }

    func checkUpdates() {
        if let updater {
            updater.checkForUpdates(nil)
        } else {
            NSWorkspace.shared.open(URL(string: "https://github.com/Proton1917/link-downloader/releases")!)
        }
    }

    func reconnect() {
        connectionError = nil
        retryDelay?.cancel()
    }

    private func listen() async {
        var delay = 2
        while true {
            do {
                try await Service.helper("ensure")
                for try await event in Service.events() {
                    switch event {
                    case .connected:
                        delay = 2
                        connected = true
                        connectionError = nil
                        await synchronize()
                    case .tasks(let changes):
                        if let removed = changes.removed {
                            let ids = Set(removed)
                            downloads.removeAll { ids.contains($0.id) }
                        }
                        let updates = changes.updated ?? []
                        if !updates.isEmpty {
                            var byID = Dictionary(uniqueKeysWithValues: downloads.map { ($0.id, $0) })
                            for task in updates {
                                let previous = byID.updateValue(task, forKey: task.id)
                                if notifications && previous?.status != task.status &&
                                    (task.isComplete || task.status == "failed") {
                                    notify(task)
                                }
                            }
                            downloads = byID.values.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
                        }
                    case .progress(let progress):
                        guard let items = progress.items, !items.isEmpty else { continue }
                        let index = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                        for i in downloads.indices where downloads[i].status == "running" {
                            guard let item = index[downloads[i].id] else { continue }
                            downloads[i].size = item.size
                            downloads[i].downloaded = item.downloaded
                            downloads[i].speed = item.speed
                            downloads[i].eta = item.eta
                            downloads[i].phase = item.phase
                        }
                    case .settings(let saved): settings = saved
                    case .captcha: await loadCaptcha()
                    case .fatal(let reason): issues["pan"] = reason
                    case .other: continue
                    }
                }
            } catch {
                connected = false
                connectionError = error.localizedDescription
                retryDelay = Task { [delay] in try? await Task.sleep(for: .seconds(delay)) }
                await retryDelay?.value
                retryDelay = nil
                delay = min(delay * 2, 30)
            }
        }
    }

    func synchronize() async {
        await refreshTasks()
        guard issues["pan"] == nil else {
            accounts = []
            captcha = nil
            return
        }
        do {
            settings = try await Service.call("getSettings")
            accounts = try await Service.call("accounts")
            await loadCaptcha()
        } catch { errorMessage = error.localizedDescription }
    }

    func refreshTasks() async {
        do {
            let snapshot: TaskSnapshot = try await Service.call("taskSnapshot")
            downloads = snapshot.tasks
            issues = snapshot.issues
        } catch { errorMessage = error.localizedDescription }
    }

    func reveal(_ task: Download) {
        guard let path = task.filePath, FileManager.default.fileExists(atPath: path) else {
            errorMessage = "文件已移动或删除，请检查下载目录"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    func loadCaptcha() async {
        do {
            let challenge: [Captcha] = try await Service.call("pendingCaptchas")
            captcha = challenge.first
        } catch { errorMessage = error.localizedDescription }
    }

    func control(_ method: String, _ task: Download) {
        guard busyTasks.insert(task.id).inserted else { return }
        Task {
            defer { busyTasks.remove(task.id) }
            do {
                try await Service.execute(method, Params(id: task.id))
                await refreshTasks()
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func setNotifications(_ enabled: Bool) async {
        do {
            if enabled {
                let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                guard allowed else {
                    throw ServiceError("请在“系统设置 → 通知”中允许链接下载器发送通知")
                }
            }
            notifications = enabled
            UserDefaults.standard.set(enabled, forKey: "notifyOnDownload")
        } catch { errorMessage = error.localizedDescription }
    }

    private func notify(_ task: Download) {
        let content = UNMutableNotificationContent()
        content.title = task.isComplete ? "下载完成" : "下载失败"
        content.body = task.name
        content.sound = .default
        let request = UNNotificationRequest(identifier: task.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Task { @MainActor in self.errorMessage = error.localizedDescription }
            }
        }
    }
}
