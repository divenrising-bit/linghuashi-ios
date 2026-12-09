import Foundation
import Network

/// 和安卓壳里的 shouldInterceptRequest 等价：在 127.0.0.1:39611 起一个只读 HTTP 服务，
/// 把游戏当成本地站点加载，页面的相对路径、Origin、WebSocket 行为都跟安卓版一致。
final class LocalServer {

    static let shared = LocalServer()

    private let queue = DispatchQueue(label: "lhs.local.server", qos: .userInitiated, attributes: .concurrent)
    private var listener: NWListener?
    private(set) var port: UInt16 = 39611

    /// 更新下来的资源优先，其次才是包里自带的
    var gameRoots: [URL] = []

    private init() { }

    func start() throws {
        let candidates: [UInt16] = [39611, 39612, 39613, 39621]
        var lastError: Error?
        for candidate in candidates {
            do {
                try listen(on: candidate)
                port = candidate
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "LocalServer", code: -1,
                                   userInfo: [NSLocalizedDescriptionKey: "无法监听本地端口"])
    }

    private func listen(on port: UInt16) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "LocalServer", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "端口非法"])
        }

        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
        let l = try NWListener(using: params, on: nwPort)
        l.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        var startError: Error?
        let sem = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            switch state {
            case .ready:
                sem.signal()
            case .failed(let err):
                startError = err
                sem.signal()
            default:
                break
            }
        }
        l.start(queue: queue)
        _ = sem.wait(timeout: .now() + 3)
        if let err = startError {
            l.cancel()
            throw err
        }
        listener = l
    }

    // MARK: - 连接处理

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()

        func pump() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let d = data, !d.isEmpty {
                    buffer.append(d)
                }
                if let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
                    self.respond(to: head, on: connection)
                    return
                }
                if error != nil || isComplete || buffer.count > 256 * 1024 {
                    connection.cancel()
                    return
                }
                pump()
            }
        }
        pump()
    }

    private func respond(to head: String, on connection: NWConnection) {
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            send(status: 400, reason: "Bad Request", mime: "text/plain",
                 body: Data(), extra: "", on: connection)
            return
        }
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            send(status: 400, reason: "Bad Request", mime: "text/plain",
                 body: Data(), extra: "", on: connection)
            return
        }

        let method = parts[0].uppercased()
        let rawTarget = parts[1]
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        guard method == "GET" || method == "HEAD" else {
            send(status: 405, reason: "Method Not Allowed", mime: "text/plain",
                 body: Data(), extra: "", on: connection)
            return
        }

        guard let fileURL = resolve(rawTarget: rawTarget) else {
            send(status: 404, reason: "Not Found", mime: "text/plain",
                 body: Data("not found".utf8), extra: "", on: connection)
            return
        }

        let fileData: Data
        do {
            fileData = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        } catch {
            send(status: 404, reason: "Not Found", mime: "text/plain",
                 body: Data("not found".utf8), extra: "", on: connection)
            return
        }

        let mime = LocalServer.mimeType(for: fileURL.pathExtension)
        let total = fileData.count

        // Range 请求（音频、大资源会用到）
        if let rangeHeader = headers["range"],
           let range = LocalServer.parseRange(rangeHeader, total: total) {
            let slice = fileData.subdata(in: range)
            let extra = "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(total)\r\n"
            send(status: 206, reason: "Partial Content", mime: mime, body: slice,
                 extra: extra, on: connection, headOnly: method == "HEAD")
            return
        }

        send(status: 200, reason: "OK", mime: mime, body: fileData, extra: "",
             on: connection, headOnly: method == "HEAD")
    }

    private func send(status: Int, reason: String, mime: String, body: Data,
                      extra: String, on connection: NWConnection, headOnly: Bool = false) {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(mime)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n"
        head += extra
        head += "\r\n"

        var payload = Data(head.utf8)
        if !headOnly {
            payload.append(body)
        }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - 路径解析

    private func resolve(rawTarget: String) -> URL? {
        var path = rawTarget
        if let questionMark = path.firstIndex(of: "?") {
            path = String(path[..<questionMark])
        }
        if let hash = path.firstIndex(of: "#") {
            path = String(path[..<hash])
        }
        path = path.removingPercentEncoding ?? path
        if path.isEmpty || path == "/" {
            path = "/index.html"
        }
        guard !path.contains("..") else { return nil }

        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        for root in gameRoots {
            let candidate = root.appendingPathComponent(relative)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    // MARK: - 工具

    private static func parseRange(_ header: String, total: Int) -> Range<Int>? {
        guard header.hasPrefix("bytes=") else { return nil }
        let spec = String(header.dropFirst("bytes=".count))
        let pieces = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2 else { return nil }

        if pieces[0].isEmpty, let tail = Int(pieces[1]) {
            let length = min(tail, total)
            let start = max(0, total - length)
            return start..<total
        }
        guard let start = Int(pieces[0]) else { return nil }
        let end: Int
        if pieces[1].isEmpty {
            end = total
        } else if let value = Int(pieces[1]) {
            end = min(value + 1, total)
        } else {
            return nil
        }
        guard start < end, start < total else { return nil }
        return start..<end
    }

    private static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "svg": return "image/svg+xml"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "mp4": return "video/mp4"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "bin", "dat": return "application/octet-stream"
        case "txt", "xml": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}


