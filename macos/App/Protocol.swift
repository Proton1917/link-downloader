import Foundation

struct Settings: Codable, Equatable {
    var downloadDir: String
    var maxConcurrent: Int
    var connsPerTask: Int
    var maxAutoRetries: Int
    var speedLimitKB: Int64
    var proxy: String
    var clipboardWatch: Bool
    var closeAction: String
    var theme: String
}

struct Download: Decodable, Identifiable {
    let id: String
    let provider: String
    let name: String
    let status: String
    let filePath: String?
    let saveDir: String?
    let createdAt: Int64?
    let needLogin: Bool?
    let verified: String?
    let error: String?
    var size: Int64?
    var downloaded: Int64?
    var speed: Int64?
    var eta: Int64?
    var phase: String?

    var isActive: Bool { status == "running" || status == "queued" }
    var isComplete: Bool { status == "completed" }
    var canCancel: Bool { isActive || status == "paused" || status == "failed" }

    var stateLabel: String {
        switch status {
        case "queued": "等待中"
        case "paused": "已暂停"
        case "running":
            switch phase {
            case "merging": "合并中"
            case "reconnecting": "正在重新连接"
            case nil, "", "downloading": "下载中"
            default: phase ?? "下载中"
            }
        case "failed": "下载失败"
        case "completed": "已完成"
        case "canceled", "cancelled": "已取消"
        default: status
        }
    }
}

struct TaskSnapshot: Decodable {
    let tasks: [Download]
    let issues: [String: String]
}

struct TaskChanges: Decodable {
    let updated: [Download]?
    let removed: [String]?
}

struct ProgressChanges: Decodable {
    struct Item: Decodable {
        let id: String
        let size: Int64
        let downloaded: Int64
        let speed: Int64
        let eta: Int64?
        let phase: String?
    }
    let items: [Item]?
}

struct Detection: Decodable {
    let shares: [ShareLink]
    let direct: [String]
    let unknown: [String]
}

struct ShareLink: Codable {
    let provider: String
    let providerName: String
    let url: String
    let id: String
    let pwd: String
    let extra: [String: String]?
}

struct Share: Decodable {
    let sessionId: String
    let title: String
    let entries: [Entry]?
    let needPassword: Bool
    let passwordLabel: String
    let wrongPassword: Bool
    let downloadNote: String
}

struct Entry: Codable, Identifiable {
    let id: String
    let name: String
    let isDir: Bool
    let size: Int64
    let path: String
    let modTime: Int64
}

struct Video: Decodable {
    struct Format: Decodable, Identifiable {
        let id: String
        let label: String
        let ext: String?
        let size: Int64?
    }
    let title: String
    let formats: [Format]
}

struct AddResult: Decodable {
    let added: [Download]?
    let errors: [String]?
}

struct Account: Decodable, Identifiable {
    var id: String { provider }
    let provider: String
    let providerName: String
    let loggedIn: Bool
    let expired: Bool
    let nickname: String
    let vip: String
    let canLogin: Bool
    let note: String
}

struct QRLogin: Decodable {
    let id: String
    let image: String
    let hint: String
    let link: String?
    let link2: String?
}

struct QRState: Decodable {
    let state: String
    let message: String?
}

struct Captcha: Decodable, Identifiable {
    let id: String
    let prompt: String
    let image: String
}

struct Params: Encodable {
    var id: String?
    var text: String?
    var urls: [String]?
    var url: String?
    var format: String?
    var sessionId: String?
    var dirId: String?
    var entries: [Entry]?
    var saveDir: String?
    var link: ShareLink?
    var pwd: String?
    var settings: Settings?
    var provider: String?
    var qrId: String?
    var force: Bool?
    var code: String?
}
