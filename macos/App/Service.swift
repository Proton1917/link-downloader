import Darwin
import Foundation

struct ServiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

enum ServiceEvent: Decodable {
    case connected, captcha, other
    case tasks(TaskChanges)
    case progress(ProgressChanges)
    case settings(Settings)
    case fatal(String)

    private enum Keys: CodingKey { case event, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        switch try values.decode(String.self, forKey: .event) {
        case "ready": self = .connected
        case "tasks": self = .tasks(try values.decode(TaskChanges.self, forKey: .data))
        case "progress": self = .progress(try values.decode(ProgressChanges.self, forKey: .data))
        case "settings": self = .settings(try values.decode(Settings.self, forKey: .data))
        case "fatal": self = .fatal(try values.decode(String.self, forKey: .data))
        case "captcha": self = .captcha
        default: self = .other
        }
    }
}

enum Service {
    struct LoginStatus: Decodable { let enabled: Bool }

    private struct Request: Encodable {
        let id = 1
        let method: String
        let params: Params
    }

    private struct Reply<T: Decodable>: Decodable {
        let result: T?
        let error: String?
    }

    // 阻塞式 socket 和辅助进程均在系统调度队列执行，避免占用 Swift 协作线程池。
    private static func background<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result(catching: body))
            }
        }
    }

    @discardableResult
    static func helper(_ arguments: String...) async throws -> Data {
        try await background {
            guard let executable = Bundle.main.executableURL else {
                throw ServiceError("请从应用程序文件夹打开链接下载器")
            }
            let process = Process()
            process.executableURL = executable.deletingLastPathComponent().appending(path: "linkctl")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                if let failure = try? JSONDecoder().decode(Failure.self, from: output), let message = failure.error {
                    throw ServiceError(message)
                }
                let detail = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw ServiceError(detail.isEmpty ? "linkctl 退出，状态码 \(process.terminationStatus)" : detail)
            }
            return output
        }
    }

    static func call<T: Decodable & Sendable>(_ method: String, _ params: Params = Params()) async throws -> T {
        try await background {
            let reply: Reply<T> = try Channel(method, params).read()
            if let error = reply.error { throw ServiceError(error) }
            guard let result = reply.result else { throw ServiceError("服务返回了空结果（\(method)）") }
            return result
        }
    }

    static func execute(_ method: String, _ params: Params) async throws {
        try await background {
            let reply: Failure = try Channel(method, params).read()
            if let error = reply.error { throw ServiceError(error) }
        }
    }

    private struct Failure: Decodable { let error: String? }

    static func events() -> AsyncThrowingStream<ServiceEvent, Error> {
        AsyncThrowingStream { stream in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let channel = try Channel("subscribe", Params())
                    let reply: Reply<Bool> = try channel.read()
                    guard reply.result == true else {
                        throw ServiceError(reply.error ?? "订阅下载进度失败")
                    }
                    stream.yield(.connected)
                    while true {
                        let event: ServiceEvent = try channel.read()
                        if case .terminated = stream.yield(event) { return }
                    }
                } catch {
                    stream.finish(throwing: error)
                }
            }
        }
    }

    private final class Channel {
        private let file: UnsafeMutablePointer<FILE>
        private let decoder = JSONDecoder()

        init(_ method: String, _ params: Params) throws {
            var data = try JSONEncoder().encode(Request(method: method, params: params))
            data.append(10)
            let environment = ProcessInfo.processInfo.environment
            let home = environment["LINK_DOWNLOADER_HOME"] ?? FileManager.default
                .homeDirectoryForCurrentUser.appending(path: "Library/Application Support/LinkDownloader").path
            let path = Array(URL(filePath: home).appending(path: "service.sock").path.utf8) + [0]
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else {
                throw ServiceError("服务路径过长，请缩短 LINK_DOWNLOADER_HOME")
            }
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw Self.socketError() }
            guard let stream = fdopen(descriptor, "r") else {
                let error = Self.socketError()
                close(descriptor)
                throw error
            }
            file = stream
            var enabled: Int32 = 1
            let size = socklen_t(MemoryLayout.size(ofValue: enabled))
            guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, size) == 0 else {
                throw Self.socketError()
            }
            if method != "subscribe" {
                var timeout = timeval(tv_sec: 200, tv_usec: 0)
                let length = socklen_t(MemoryLayout<timeval>.size)
                guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, length) == 0 else {
                    throw Self.socketError()
                }
            }
            let connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard connected == 0 else { throw Self.socketError() }
            try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        }

        deinit { fclose(file) }

        func read<T: Decodable>() throws -> T {
            var line: UnsafeMutablePointer<CChar>?
            var capacity = 0
            let count = getline(&line, &capacity, file)
            defer { free(line) }
            guard count > 0, let line else {
                throw ServiceError("下载服务已断开连接")
            }
            return try decoder.decode(T.self, from: Data(bytes: line, count: count))
        }

        private static func socketError() -> ServiceError {
            ServiceError("连接下载服务失败（\(String(cString: strerror(errno)))）")
        }
    }
}
