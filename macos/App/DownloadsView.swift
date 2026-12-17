import SwiftUI

struct DownloadsView: View {
    let model: Model
    @State private var query = ""
    @FocusState private var searching: Bool

    private var tasks: [Download] {
        let tasks = switch model.page {
        case .active: model.active
        case .completed: model.completed
        default: model.downloads
        }
        return query.isEmpty ? tasks : tasks.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let tasks = self.tasks
        VStack(spacing: 0) {
            HStack {
                PageTitle(text: model.page.rawValue, count: tasks.count)
                Spacer()
                HStack(spacing: 8) {
                    Button { searching = true } label: {
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                    }.buttonStyle(.plain).keyboardShortcut("f").accessibilityLabel("搜索文件名")
                    TextField("搜索文件名", text: $query).textFieldStyle(.plain).focused($searching)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索").buttonStyle(.plain).foregroundStyle(Palette.muted)
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12).frame(width: 202, height: 32).paper(radius: 9)
            }
            .pageWidth().padding(.vertical, 17)
            if tasks.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: query.isEmpty ? model.page.icon : "magnifyingglass")
                        .font(.system(size: 34, weight: .light)).foregroundStyle(Palette.muted)
                    Text(model.connected ? (query.isEmpty ? emptyTitle : "搜索结果为空") : "正在连接下载服务")
                        .foregroundStyle(Palette.body)
                    if query.isEmpty {
                        Button("新建下载") { model.page = .create }.buttonStyle(ActionStyle(.primary))
                    } else {
                        Button("清空搜索") { query = "" }.buttonStyle(ActionStyle(.bordered))
                    }
                }.padding(.bottom, 80).frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tasks) { task in
                            DownloadRow(model: model, task: task)
                            Rectangle().fill(Palette.line).frame(height: 0.5)
                        }
                    }.pageWidth().padding(.bottom, 30)
                }
            }
        }
    }

    private var emptyTitle: String {
        switch model.page {
        case .active: "下载队列为空"
        case .completed: "下载完成的文件会显示在这里"
        default: "下载历史为空"
        }
    }
}

private struct DownloadRow: View {
    let model: Model
    let task: Download

    private var statusColor: Color {
        switch task.status {
        case "failed": Palette.danger
        case "completed": Palette.success
        case "running": Palette.accent
        default: Palette.muted
        }
    }

    private var symbol: String {
        if task.provider == "video" { return "film" }
        if task.provider == "torrent" { return "square.stack.3d.up" }
        switch (task.name as NSString).pathExtension.lowercased() {
        case "mp4", "mov", "mkv", "webm": return "film"
        case "mp3", "m4a", "flac", "wav": return "music.note"
        case "jpg", "jpeg", "png", "gif", "webp": return "photo"
        case "zip", "tar", "rar", "gz", "7z": return "archivebox"
        default: return "doc.text"
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            if ["baidu", "quark", "pan123", "mega", "pikpak"].contains(task.provider) {
                CloudMark(provider: task.provider)
            } else {
                Image(systemName: symbol).font(.system(size: 19, weight: .regular))
                    .foregroundStyle(Palette.body).frame(width: 44, height: 44)
                    .background(Palette.selected.opacity(0.68), in: .rect(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(task.name).font(.system(size: 15, weight: .medium))
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    if task.canCancel, let size = task.size, size > 0 {
                        Text(ratio(size), format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    }
                }
                if task.canCancel, let size = task.size, size > 0 {
                    GeometryReader { area in
                        Capsule().fill(Palette.line).overlay(alignment: .leading) {
                            Capsule().fill(statusColor).frame(width: area.size.width * ratio(size))
                        }
                    }
                    .frame(height: 4)
                    .accessibilityLabel("下载进度")
                    .accessibilityValue(Text(ratio(size), format: .percent))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { details }
                    VStack(alignment: .leading, spacing: 4) { details }
                }
                .font(.system(size: 12)).foregroundStyle(Palette.muted).monospacedDigit()
                if let error = task.error, !error.isEmpty {
                    Text(error).font(.callout).foregroundStyle(Palette.danger).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 1) { TaskActions(model: model, task: task) }
                .labelStyle(.iconOnly).imageScale(.large).buttonStyle(ActionStyle())
        }
        .padding(.vertical, 18)
        .contentShape(Rectangle())
        .contextMenu { TaskActions(model: model, task: task) }
    }

    private func ratio(_ total: Int64) -> Double {
        min(1, max(0, Double(task.downloaded ?? 0) / Double(total)))
    }

    @ViewBuilder private var details: some View {
        Text(task.stateLabel).foregroundStyle(statusColor)
        if task.isComplete {
            Text(byteCount(task.size ?? task.downloaded ?? 0))
            if let verified = task.verified, !verified.isEmpty {
                Label(verified, systemImage: "checkmark.shield")
            }
        } else {
            Text(byteCount(task.downloaded ?? 0) + ((task.size ?? 0) > 0 ? " / \(byteCount(task.size ?? 0))" : ""))
        }
        if task.status == "running" {
            Text("\(byteCount(task.speed ?? 0))/s").foregroundStyle(Palette.body)
            if let eta = task.eta, eta > 0 {
                Text("剩余 \(Duration.seconds(eta).formatted(.time(pattern: .hourMinuteSecond)))")
            }
        } else if let timestamp = task.createdAt {
            Text(Date(timeIntervalSince1970: Double(timestamp) / 1000), format: .dateTime.month().day().hour().minute())
        }
    }
}

struct TaskActions: View {
    let model: Model
    let task: Download

    var body: some View {
        Group {
            if task.needLogin == true {
                Button { model.page = .accounts } label: { Label("登录", systemImage: "person.crop.circle") }.help("登录")
            }
            if task.isActive {
                Button { model.control("pause", task) } label: { Label("暂停", systemImage: "pause.circle") }.help("暂停")
            } else if task.status == "paused" {
                Button { model.control("resume", task) } label: { Label("继续", systemImage: "play.circle") }.help("继续")
            } else if task.status == "failed" {
                Button { model.control("retry", task) } label: { Label("重试", systemImage: "arrow.clockwise.circle") }.help("重试")
            }
            if task.canCancel {
                Button {
                    let alert = NSAlert()
                    alert.messageText = "取消下载“\(task.name)”？"
                    alert.addButton(withTitle: "保留任务")
                    alert.addButton(withTitle: "取消下载")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertSecondButtonReturn { model.control("cancelTask", task) }
                } label: { Label("取消下载", systemImage: "xmark.circle") }
                    .help("取消下载")
            }
        }
        .disabled(!model.connected || model.busyTasks.contains(task.id))
        if let path = task.filePath, !path.isEmpty, task.isComplete {
            Button { model.reveal(task) } label: { Label("在 Finder 中显示", systemImage: "magnifyingglass") }
                .help("在 Finder 中显示")
        }
    }
}
