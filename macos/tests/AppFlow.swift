import AppKit
import SwiftUI
@testable import DownloaderUI

@main
struct AppFlow {
    @MainActor static func main() {
        Task { @MainActor in
            do {
                try await run()
                NSApp.terminate(nil)
            } catch {
                print("窗口测试失败，\(error)")
                exit(1)
            }
        }
        LinkDownloader.main()
    }

    @MainActor static func wait(_ target: String, _ ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(25)
        while !ready() {
            if let reason = Model.shared.errorMessage { throw ServiceError(reason) }
            guard ContinuousClock.now < end else {
                let windows = NSApp.windows.map { "\($0.title) \($0.frame.size)" }
                throw ServiceError("等待\(target)超时，\(Model.shared.connectionError ?? Model.shared.composer.message ?? windows.description)")
            }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    @MainActor static func capture(_ name: String, window: NSWindow) async throws {
        try await Task.sleep(for: .milliseconds(450))
        guard let view = window.contentView?.superview else { throw ServiceError("窗口内容已关闭") }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let scale = window.backingScaleFactor
        guard let layer = view.layer,
              let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: image)?.cgContext else {
            throw ServiceError("窗口绘制缓冲区创建失败")
        }
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            context.scaleBy(x: scale, y: scale)
            layer.render(in: context)
            context.setBlendMode(.destinationOver)
            context.setFillColor(NSColor.windowBackgroundColor.cgColor)
            context.fill(view.bounds)
            context.setBlendMode(.normal)
        }
        let file = URL(filePath: try input("SCREENSHOTS")).appending(path: name + ".png")
        guard let data = image.representation(using: .png, properties: [:]) else {
            throw ServiceError("截图编码失败")
        }
        try data.write(to: file)
        print("已记录 \(name)，窗口尺寸 \(view.bounds.size)，\(window.effectiveAppearance.name.rawValue)")
    }

    static func input(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment["FLOW_" + name] else { throw ServiceError(name) }
        return value
    }

    @MainActor static func theme(_ value: String) async throws {
        var settings: DownloaderUI.Settings = try await Service.call("getSettings")
        settings.theme = value
        let saved: DownloaderUI.Settings = try await Service.call("saveSettings", Params(settings: settings))
        Model.shared.settings = saved
    }

    @MainActor static func run() async throws {
        let model = Model.shared
        let form = model.composer
        try await wait("下载服务") {
            model.connected && model.settings != nil && !model.accounts.isEmpty
        }
        if !NSApp.windows.contains(where: { $0.canBecomeMain }) {
            let menus = NSApp.mainMenu?.items.compactMap(\.submenu) ?? []
            for menu in menus {
                if let index = menu.items.firstIndex(where: { $0.keyEquivalent == "n" && $0.title == Page.create.rawValue }) {
                    menu.performActionForItem(at: index)
                    break
                }
            }
        }
        try await wait("新建下载窗口") { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else {
            throw ServiceError("主窗口已关闭")
        }
        window.setContentSize(NSSize(width: 1010, height: 680))
        try await theme("light")
        model.page = .create
        try await capture("01-new", window: window)
        let base = try input("BASE")
        form.input = [try input("TORRENT"), base + "/sintel.mpd"].joined(separator: "\n")
        await form.detect()
        guard let share = form.items.first(where: { $0.share != nil }),
              let video = form.items.first(where: { $0.share == nil }) else {
            throw ServiceError("链接识别结果异常")
        }
        video.kind = .video
        video.resolve()
        share.resolve()
        try await wait("视频与种子解析") { !share.loading && !video.loading }
        guard let entries = share.session?.entries, entries.count >= 2, let format = video.video?.formats.first else {
            throw ServiceError(share.error ?? video.error ?? "解析条目缺失")
        }
        for entry in entries.filter({ !$0.isDir }).prefix(2) {
            share.toggle(entry, checked: true)
        }
        guard share.chosen.count == 2 && video.format == format.id else {
            throw ServiceError("勾选文件与视频清晰度异常")
        }
        window.setContentSize(NSSize(width: 1010, height: 760))
        try await capture("02-selection", window: window)
        window.setContentSize(NSSize(width: 1010, height: 680))
        form.reset()
        form.input = base + "/trailer.mp4\n" + base + "/LICENSE"
        await form.detect()
        guard form.selectedCount == 2 else { throw ServiceError("批量链接识别异常") }
        await form.download(model)
        try await wait("直链进度") { model.active.contains { $0.name == "trailer.mp4" && ($0.speed ?? 0) > 0 && ($0.downloaded ?? 0) > 0 } }
        guard let task = model.active.first(where: { $0.name == "trailer.mp4" }) else {
            throw ServiceError("下载队列缺少视频")
        }
        try await capture("03-progress", window: window)
        model.control("pause", task)
        try await wait("暂停生效") { model.downloads.contains { $0.id == task.id && $0.status == "paused" } }
        let state = try await Service.helper("task", task.id)
        let paused = try JSONDecoder().decode(Download.self, from: state)
        guard paused.status == "paused" else { throw ServiceError("CLI 读取到的暂停状态有差异") }
        try await theme("dark")
        try await capture("04-paused-dark", window: window)
        model.page = .accounts
        try await capture("05-accounts", window: window)
        model.page = .settings
        try await capture("06-settings", window: window)
        model.page = .completed
        try await capture("07-completed", window: window)
        model.page = .history
        try await capture("08-history", window: window)
        model.page = .active
        try await Service.helper("resume", task.id)
        try await wait("CLI 恢复下载") { model.downloads.contains { $0.id == task.id && $0.status == "running" } }
        window.performClose(nil)
        try await wait("关闭主窗口后完成传输") {
            !window.isVisible && model.completed.contains { $0.id == task.id }
        }
        print("界面创建任务，CLI 确认暂停并恢复，窗口关闭后后台完成下载")
    }
}
