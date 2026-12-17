import AppKit
import Observation

@MainActor @Observable
final class Composer {
    var input = ""
    var destination = ""
    var items: [Candidate] = []
    var message: String?
    var busy = false
    var selectedCount: Int { items.reduce(0) { $0 + $1.selectedCount } }

    func paste() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            message = "请先复制下载链接"
            return
        }
        input += (input.isEmpty || input.hasSuffix("\n") ? "" : "\n") + text
        message = nil
    }

    func reset() {
        for item in items { item.close() }
        items = []
        message = nil
    }

    func detect(videoOnly: Bool = false) async {
        busy = true
        defer { busy = false }
        do {
            if videoOnly {
                let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: address, encodingInvalidCharacters: false),
                      ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
                    message = "请粘贴一个完整的视频网址"
                    return
                }
                reset()
                let item = Candidate(url: address)
                item.kind = .video
                items = [item]
                item.resolve()
                return
            }
            let found: Detection = try await Service.call("detect", Params(text: input))
            reset()
            items = found.shares.map { Candidate(url: $0.url, share: $0) }
                + found.direct.map { Candidate(url: $0) }
            if !found.unknown.isEmpty {
                message = "有 \(found.unknown.count) 条网盘网址需要完整的分享链接"
            } else if items.isEmpty {
                message = "请粘贴完整的下载链接，再点“解析链接”"
            }
            for item in items where item.kind != .direct && item.share?.provider != "torrent" {
                item.resolve()
            }
        } catch { message = error.localizedDescription }
    }

    func download(_ model: Model) async {
        busy = true
        defer { busy = false }
        message = nil
        let direct = items.filter { $0.kind == .direct && $0.selected }
        let selected = items.filter { $0.kind != .direct && $0.selectedCount > 0 }
        let pending = items.filter {
            ($0.kind == .share && ($0.session == nil || !$0.note.isEmpty)) ||
                ($0.kind == .video && $0.video == nil)
        }
        var added = 0
        var problems: [String] = []
        if !direct.isEmpty {
            do {
                let params = Params(urls: direct.map(\.url), saveDir: destination)
                let result: AddResult = try await Service.call("download", params)
                added += result.added?.count ?? 0
                problems += result.errors ?? []
                for item in direct { item.selected = false }
            } catch { problems.append(error.localizedDescription) }
        }
        for item in selected {
            do {
                let result: AddResult
                if let session = item.session {
                    let params = Params(sessionId: session.sessionId, entries: item.chosen, saveDir: destination)
                    result = try await Service.call("addShareTasks", params)
                } else {
                    let params = Params(url: item.url, format: item.format, saveDir: destination)
                    result = try await Service.call("downloadVideo", params)
                }
                added += result.added?.count ?? 0
                problems += result.errors ?? []
                item.chosen = []
                item.selected = false
            } catch { problems.append(error.localizedDescription) }
        }
        if added > 0 { await model.refreshTasks() }
        if !problems.isEmpty {
            message = (added > 0 ? "已添加 \(added) 项。\n" : "") + problems.joined(separator: "\n")
        } else if added == 0 {
            message = "所选目录为空，请选择其他文件"
        } else if !pending.isEmpty {
            message = "已添加 \(added) 项，另有 \(pending.count) 条链接待处理"
        } else {
            reset()
            input = ""
            model.page = .active
        }
    }
}

@MainActor @Observable
final class Candidate: Identifiable {
    enum Kind: String { case direct = "直链", share = "分享", video = "视频" }
    let id = UUID()
    let url: String
    let share: ShareLink?
    var kind: Kind
    var selected = true
    var loading = false
    var error: String?
    var video: Video?
    var format = ""
    var session: Share?
    var note = ""
    var password = ""
    var passwordLabel: String?
    var chosen: [Entry] = []
    var folders: [String: [Entry]] = [:]
    var expanded = Set<String>()
    var loadingFolders = Set<String>()
    private var closed = false

    init(url: String, share: ShareLink? = nil) {
        self.url = url
        self.share = share
        let host = URL(string: url)?.host()?.lowercased() ?? ""
        let mediaSites = ["youtube.com", "youtu.be", "bilibili.com", "b23.tv", "douyin.com", "tiktok.com",
                          "vimeo.com", "x.com", "twitter.com", "instagram.com", "xiaohongshu.com", "xhslink.com",
                          "kuaishou.com", "weibo.com", "facebook.com", "twitch.tv", "ixigua.com", "acfun.cn"]
        let isVideo = mediaSites.contains { host == $0 || host.hasSuffix("." + $0) }
        kind = share != nil ? .share : (isVideo ? .video : .direct)
    }

    var selectedCount: Int {
        switch kind {
        case .share: note.isEmpty && !loading ? chosen.count : 0
        case .direct: selected ? 1 : 0
        case .video: selected && !format.isEmpty ? 1 : 0
        }
    }

    var title: String {
        if let video { return video.title }
        if let session, !session.title.isEmpty { return session.title }
        if let share { return share.providerName }
        let address = URL(string: url)
        let filename = address?.lastPathComponent ?? ""
        return filename.isEmpty || filename == "/" ? address?.host() ?? kind.rawValue : filename
    }

    var origin: String {
        let address = URL(string: url)
        let host = address?.host() ?? ""
        if let share { return share.providerName + (host.isEmpty ? "" : " · " + host) }
        return host
    }

    func close() {
        closed = true
        if let session { Self.release(session) }
    }

    private static func release(_ session: Share) {
        Task { try? await Service.execute("closeShare", Params(sessionId: session.sessionId)) }
    }

    func resolve() {
        guard !loading else { return }
        error = nil
        if kind == .direct {
            video = nil
            format = ""
            return
        }
        loading = true
        Task {
            defer { loading = false }
            do {
                if let share {
                    let opened: Share = try await Service.call("openShare", Params(link: share, pwd: password))
                    if opened.needPassword {
                        passwordLabel = opened.passwordLabel
                        error = opened.wrongPassword ? "\(opened.passwordLabel)错误，请重新输入" : nil
                    } else if closed {
                        Self.release(opened)
                    } else {
                        if let session { Self.release(session) }
                        session = opened
                        note = opened.downloadNote
                        passwordLabel = nil
                        password = ""
                        folders = [:]
                        expanded = []
                        chosen = []
                    }
                } else {
                    let media: Video = try await Service.call("videoFormats", Params(url: url))
                    guard let first = media.formats.first else {
                        throw ServiceError("请检查视频链接或切换为直链")
                    }
                    video = media
                    format = first.id
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func refreshNote() async {
        guard let session else { return }
        do {
            let result: String = try await Service.call("downloadNote", Params(sessionId: session.sessionId))
            if self.session?.sessionId == session.sessionId { note = result }
        } catch { self.error = error.localizedDescription }
    }

    func expand(_ entry: Entry) {
        if expanded.remove(entry.id) != nil { return }
        expanded.insert(entry.id)
        guard let session, folders[entry.id] == nil, loadingFolders.insert(entry.id).inserted else { return }
        Task {
            defer { loadingFolders.remove(entry.id) }
            do {
                let params = Params(sessionId: session.sessionId, dirId: entry.id)
                let children: [Entry] = try await Service.call("listDir", params)
                if self.session?.sessionId == session.sessionId { folders[entry.id] = children }
            } catch {
                expanded.remove(entry.id)
                self.error = error.localizedDescription
            }
        }
    }

    func isIncluded(_ entry: Entry) -> Bool {
        chosen.contains { $0.isDir && entry.path.hasPrefix($0.path + "/") }
    }

    func toggle(_ entry: Entry, checked: Bool) {
        chosen.removeAll { $0.id == entry.id || (entry.isDir && $0.path.hasPrefix(entry.path + "/")) }
        if checked { chosen.append(entry) }
    }
}
