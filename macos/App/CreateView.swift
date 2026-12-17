import SwiftUI

struct CreateView: View {
    let model: Model
    @Bindable var composer: Composer
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if composer.items.isEmpty { newDownload } else { selection }
        }.disabled(composer.busy)
    }

    private var newDownload: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 13) {
                DownloadMark(size: 47)
                Text("今天想下载什么？")
                    .font(.system(size: 35, weight: .medium))
                    .tracking(-0.8)
            }.padding(.bottom, 29)
            editor
            HStack(spacing: 10) {
                destination
                Spacer()
                Text("⌘ ↩  解析链接").font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.top, 7).padding(.horizontal, 5)
            feedback
            Spacer()
        }
        .padding(.bottom, 100)
        .frame(maxWidth: 650)
        .padding(.horizontal, 44)
        .frame(maxWidth: .infinity)
    }

    private var destination: some View {
        DestinationButton(directory: $composer.destination, defaultPath: model.settings?.downloadDir ?? "", compact: true)
            .buttonStyle(ActionStyle())
    }

    @ViewBuilder private var feedback: some View {
        if let message = composer.message {
            ScrollView {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13)).foregroundStyle(Palette.danger).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 55).padding(.vertical, 10)
        }
    }

    private var selection: some View {
        VStack(spacing: 0) {
            HStack {
                PageTitle(text: "解析结果", count: composer.items.count)
                Spacer()
                Button { composer.reset() } label: { Label("编辑链接", systemImage: "square.and.pencil") }
                    .buttonStyle(ActionStyle(.bordered))
            }.pageWidth().padding(.vertical, 17)
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(composer.items) { item in
                        CandidateView(item: item, model: model)
                    }
                }.pageWidth().padding(.vertical, 2)
            }
            feedback.pageWidth()
            HStack(spacing: 10) {
                Text("保存到").font(.system(size: 13)).foregroundStyle(Palette.muted)
                destination
                Spacer()
                if composer.busy { ProgressView().controlSize(.small) }
                Button {
                    Task { await composer.download(model) }
                } label: {
                    Label(composer.selectedCount > 0 ? "下载所选 (\(composer.selectedCount))" : "下载所选",
                          systemImage: "arrow.down.to.line")
                }
                .buttonStyle(ActionStyle(.primary))
                .disabled(!model.connected || composer.selectedCount == 0)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .pageWidth().padding(.vertical, 16)
            .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 0.5) }
        }
    }

    private var editor: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                if composer.input.isEmpty {
                    Text(model.videoOnly ? "粘贴一个视频网址…" : "粘贴下载链接、网盘分享或视频网址，支持多条链接…")
                        .foregroundStyle(Palette.muted).padding(.leading, 5).allowsHitTesting(false)
                }
                TextEditor(text: $composer.input)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled().focused($focused)
                    .accessibilityLabel("下载链接")
            }
            .font(.system(size: 16)).lineSpacing(4)
            .frame(height: 78).padding(.horizontal, 3).padding(.top, 7)
            HStack(spacing: 5) {
                Button { composer.paste() } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }.buttonStyle(ActionStyle())
                if !composer.input.isEmpty {
                    Button("清空") { composer.input = ""; composer.message = nil; focused = true }
                        .buttonStyle(ActionStyle())
                }
                Spacer()
                Button {
                    Task { await composer.detect(videoOnly: model.videoOnly) }
                } label: {
                    if composer.busy {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold))
                    }
                }
                .buttonStyle(ActionStyle(.send))
                .accessibilityLabel("解析链接")
                .disabled(!model.connected || model.issues.count == 2 || composer.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .help("解析链接 (⌘↩)")
            }
        }
        .padding(13)
        .background(Palette.surface, in: .rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).stroke(Palette.ink.opacity(focused ? 0.29 : 0.16), lineWidth: 0.9)
        }
        .shadow(color: .black.opacity(0.045), radius: 2, y: 1)
        .shadow(color: .black.opacity(0.045), radius: 14, y: 5)
        .onAppear { focused = true }
    }
}

private struct CandidateView: View {
    @Bindable var item: Candidate
    let model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if item.kind != .share {
                    Toggle("选择", isOn: $item.selected).labelsHidden()
                }
                if let share = item.share, share.provider != "torrent" {
                    CloudMark(provider: share.provider)
                } else {
                    Image(systemName: item.kind == .direct ? "link" : item.kind == .video ? "film" : "square.stack.3d.up")
                        .font(.system(size: 19)).foregroundStyle(Palette.body)
                        .frame(width: 40, height: 40).background(Palette.inset, in: .rect(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                    if !item.origin.isEmpty && item.origin != item.title {
                        Text(item.origin).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                }
                Spacer()
                if item.loading { ProgressView().controlSize(.small) }
                if item.kind != .share && model.issues.isEmpty {
                    Picker("类型", selection: $item.kind) {
                        Text("直链").tag(Candidate.Kind.direct)
                        Text("视频").tag(Candidate.Kind.video)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 110)
                    .disabled(item.loading)
                    .onChange(of: item.kind) { item.resolve() }
                } else if item.session == nil && item.passwordLabel == nil && !item.loading && item.error == nil {
                    Button("打开分享") { item.resolve() }.buttonStyle(ActionStyle(.primary))
                }
            }
            if let passwordLabel = item.passwordLabel {
                HStack {
                    SecureField(passwordLabel, text: $item.password).textFieldStyle(.roundedBorder)
                        .onSubmit { item.resolve() }
                    Button("打开分享") { item.resolve() }.buttonStyle(ActionStyle(.primary)).disabled(item.loading || item.password.isEmpty)
                }
            }
            if let error = item.error {
                HStack {
                    Text(error).foregroundStyle(Palette.danger).textSelection(.enabled)
                    Spacer()
                    if item.passwordLabel == nil { Button("重试") { item.resolve() }.buttonStyle(ActionStyle(.bordered)) }
                }
            }
            if let video = item.video {
                Picker("清晰度", selection: $item.format) {
                    ForEach(video.formats) { format in
                        let suffix = (format.size ?? 0) > 0 ? " · " + byteCount(format.size ?? 0) : ""
                        Text(format.label + suffix).tag(format.id)
                    }
                }
                .disabled(!item.selected)
            }
            if let session = item.session {
                Divider()
                if !item.note.isEmpty {
                    HStack {
                        Text(item.note).foregroundStyle(.secondary)
                        Spacer()
                        Button("网盘账号") { model.page = .accounts }
                        Button("重新解析") { item.resolve() }.disabled(item.loading)
                    }
                }
                let entries = session.entries ?? []
                HStack {
                    Text("\(entries.count) 项").font(.system(size: 13)).foregroundStyle(Palette.muted)
                    Spacer()
                    Button("全选") { item.chosen = entries }
                    Button("取消全选") { item.chosen = [] }
                }.buttonStyle(ActionStyle())
                FileTree(entries: entries, item: item)
            }
        }
        .task { await item.refreshNote() }
        .padding(17)
        .paper()
    }
}

private struct FileTree: View {
    let entries: [Entry]
    let item: Candidate

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(entries) { entry in
                HStack(spacing: 8) {
                    Group {
                        if item.loadingFolders.contains(entry.id) {
                            ProgressView().controlSize(.mini)
                        } else if entry.isDir {
                            Button { item.expand(entry) } label: {
                                Image(systemName: item.expanded.contains(entry.id) ? "chevron.down" : "chevron.right")
                                    .font(.caption.bold())
                                    .frame(width: 16, height: 22).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("展开或折叠 \(entry.name)")
                        } else {
                            Color.clear
                        }
                    }.frame(width: 16, height: 22)
                    let included = item.isIncluded(entry)
                    Toggle(isOn: Binding(get: {
                        included || item.chosen.contains { $0.id == entry.id }
                    }, set: { item.toggle(entry, checked: $0) })) {
                        Label(entry.name, systemImage: entry.isDir ? "folder.fill" : "doc")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .disabled(included)
                    Spacer()
                    if !entry.isDir && entry.size >= 0 {
                        Text(byteCount(entry.size)).font(.system(size: 12)).foregroundStyle(Palette.muted).monospacedDigit()
                    }
                }
                if item.expanded.contains(entry.id), let children = item.folders[entry.id] {
                    if children.isEmpty {
                        Text("空文件夹").foregroundStyle(.secondary).padding(.leading, 44)
                    } else {
                        FileTree(entries: children, item: item).padding(.leading, 20)
                    }
                }
            }
        }
    }
}
