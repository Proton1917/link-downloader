import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Model.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                          willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

@main
struct LinkDownloader: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = Model.shared

    var body: some Scene {
        Window("链接下载器", id: "main") {
            MainView(model: model)
                .frame(minWidth: 840, minHeight: 560)
                .preferredColorScheme(model.settings?.theme == "dark" ? .dark :
                                      model.settings?.theme == "light" ? .light : nil)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 730)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .sidebar) {
                Button(model.sidebarVisible ? "隐藏侧边栏" : "显示侧边栏") { model.sidebarVisible.toggle() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
            }
            CommandGroup(replacing: .newItem) {
                OpenPageButton(page: .create).keyboardShortcut("n")
            }
            CommandGroup(replacing: .appSettings) {
                OpenPageButton(page: .settings).keyboardShortcut(",")
            }
            CommandGroup(after: .appInfo) {
                Button(model.updateTitle) { model.checkUpdates() }
            }
        }
        MenuBarExtra("链接下载器", systemImage: "arrow.down.circle") {
            Text(model.connected ? "\(model.active.count) 项任务 · \(byteCount(model.totalSpeed))/s" : "正在连接下载服务")
            ForEach(model.active.prefix(5)) { task in
                Menu(task.name) {
                    Text("\(task.stateLabel) · \(byteCount(task.speed ?? 0))/s")
                    TaskActions(model: model, task: task)
                }
            }
            Divider()
            OpenPageButton(page: .create)
            OpenPageButton(page: .active)
            OpenPageButton(page: .settings)
            Divider()
            Button("退出链接下载器") { NSApp.terminate(nil) }.keyboardShortcut("q")
        }
    }
}

private struct OpenPageButton: View {
    @Environment(\.openWindow) private var openWindow
    let page: Page

    var body: some View {
        Button(page.rawValue) {
            Model.shared.page = page
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct MainView: View {
    @Bindable var model: Model

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebarVisible {
                Sidebar(model: model)
                Rectangle().fill(Palette.line).frame(width: 0.5)
            }
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    if !model.sidebarVisible {
                        SidebarToggle(model: model).padding(.leading, 78)
                    }
                    Spacer()
                    if let path = model.settings?.downloadDir {
                        Button {
                            let folder = URL(filePath: path)
                            if !NSWorkspace.shared.open(folder) { model.errorMessage = "请在设置中选取现有下载目录" }
                        } label: {
                            Label("打开下载目录", systemImage: "folder")
                        }.help("打开下载目录")
                    }
                    Button { Task { await model.synchronize() } } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }.disabled(!model.connected).keyboardShortcut("r").help("刷新 (⌘R)")
                }
                .labelStyle(.iconOnly).buttonStyle(ActionStyle())
                .frame(height: 48).padding(.horizontal, 14).background(WindowDragArea())
                if let failure = model.connectionError {
                    HStack {
                        Label(failure, systemImage: "exclamationmark.triangle.fill").lineLimit(3)
                        Spacer()
                        Button("重新连接") { model.reconnect() }.buttonStyle(ActionStyle(.bordered))
                    }
                    .foregroundStyle(Palette.danger)
                    .padding(12).background(Palette.accent.opacity(0.08)).pageWidth()
                } else if !model.issues.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                        VStack(alignment: .leading, spacing: 4) {
                            if let issue = model.issues["pan"] {
                                Text("网盘与直链暂停服务，\(issue)")
                            }
                            if let issue = model.issues["video"] {
                                Text("视频队列暂停服务，\(issue)")
                            }
                        }.font(.system(size: 13)).textSelection(.enabled).lineLimit(3)
                        Spacer()
                        Button("重试") { Task { await model.synchronize() } }.buttonStyle(ActionStyle(.bordered))
                    }
                    .foregroundStyle(Palette.danger).padding(12)
                    .background(Palette.accent.opacity(0.08), in: .rect(cornerRadius: 10)).pageWidth()
                }
                switch model.page {
                case .create: CreateView(model: model, composer: model.composer)
                case .accounts: AccountsView(model: model)
                case .settings: PreferencesView(model: model)
                case .active, .completed, .history: DownloadsView(model: model).id(model.page)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .font(.system(size: 14))
        .foregroundStyle(Palette.ink)
        .tint(Palette.accent)
        .background(Palette.canvas)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(item: $model.captcha) { challenge in
            CaptchaView(model: model, challenge: challenge).interactiveDismissDisabled()
        }
        .alert("操作失败", isPresented: Binding(get: { model.errorMessage != nil }, set: {
            if !$0 { model.errorMessage = nil }
        })) {
            Button("好") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

func byteCount(_ bytes: Int64) -> String {
    bytes <= 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct DestinationButton: View {
    @Binding var directory: String
    let defaultPath: String
    var compact = false

    var body: some View {
        let path = directory.isEmpty ? defaultPath : directory
        Button {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "选择"
            if !path.isEmpty { panel.directoryURL = URL(filePath: path) }
            if panel.runModal() == .OK, let selected = panel.url {
                directory = selected.path
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text(path.isEmpty ? "默认下载目录" : compact ? URL(filePath: path).lastPathComponent :
                        (path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
            }
        }
        .help(path.isEmpty ? "选择下载目录" : path)
    }
}

private struct SidebarToggle: View {
    let model: Model

    var body: some View {
        Button { model.sidebarVisible.toggle() } label: {
            Label(model.sidebarVisible ? "隐藏侧边栏" : "显示侧边栏", systemImage: "sidebar.left")
                .font(.system(size: 15))
        }
        .labelStyle(.iconOnly).buttonStyle(ActionStyle()).help("切换侧边栏 (⌃⌘S)")
    }
}

private struct Sidebar: View {
    let model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                SidebarToggle(model: model)
            }
            .frame(height: 48).padding(.trailing, 11).background(WindowDragArea())
            Text("Link Downloader")
                .font(.custom("VDSerif-SemiBold", size: 22)).tracking(-0.65)
                .padding(.leading, 21).padding(.top, 7).padding(.bottom, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    navigation(.create)
                    navigation(.active)
                    navigation(.completed)
                    navigation(.history)
                    navigation(.accounts)
                    if !model.completed.isEmpty {
                        Text("最近下载")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
                            .padding(.leading, 12).padding(.top, 24).padding(.bottom, 4)
                        ForEach(model.completed.prefix(6)) { task in
                            Button { model.reveal(task) } label: {
                                Text(task.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                            }
                            .buttonStyle(ActionStyle()).help("在 Finder 中显示 \(task.name)")
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            VStack(spacing: 10) {
                navigation(.settings)
                Rectangle().fill(Palette.line).frame(height: 0.5).padding(.horizontal, 9)
                HStack(spacing: 7) {
                    Circle().fill(model.connected ? Palette.success : Palette.accent).frame(width: 7, height: 7)
                    Text(model.connected ? (model.issues.isEmpty ? "服务在线" : "部分服务异常") : "连接中")
                    Spacer()
                    Text("\(byteCount(model.totalSpeed))/s").monospacedDigit()
                }
                .font(.system(size: 12)).foregroundStyle(Palette.muted)
                .padding(.horizontal, 12).padding(.top, 3)
            }
            .padding(.horizontal, 10).padding(.bottom, 17).padding(.top, 6)
        }
        .frame(width: 222)
        .background(Palette.sidebar)
    }

    private func navigation(_ page: Page) -> some View {
        let selected = page == model.page
        return Button { model.page = page } label: {
            HStack(spacing: 11) {
                Image(systemName: page.icon).font(.system(size: page == .create ? 20 : 16))
                    .foregroundStyle(page == .create ? Palette.accent : Palette.body)
                    .accessibilityHidden(true)
                    .frame(width: 20)
                Text(page.rawValue)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if page == .create {
                    Text("⌘N").font(.system(size: 12)).foregroundStyle(Palette.muted)
                } else if page == .active && !model.active.isEmpty {
                    Text("\(model.active.count)").monospacedDigit().foregroundStyle(Palette.muted)
                }
            }
            .frame(height: 36).padding(.horizontal, 4)
        }
        .buttonStyle(ActionStyle())
        .background(selected ? Palette.selected : .clear, in: .rect(cornerRadius: 9))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
