import Foundation
import CryptoKit

/// 安卓壳里 UpdateManager.java 的 iOS 移植版：同样的清单、同样的 sha256 校验、同样的断点语义。
///   1) GET https://sdk.lhs.lat/game/current.json            -> {"release": "...", "manifestSHA256": "..."}
///   2) GET https://sdk.lhs.lat/game/releases/{rel}/release.json -> {"sha256": {path: sha}, "sizes": {path: size}}
///   3) GET https://sdk.lhs.lat/game/releases/{rel}/{path}    -> 单文件
final class Updater {

    static let shared = Updater()

    static let sdkBase = "https://sdk.lhs.lat"

    private let fileManager = FileManager.default
    private let workQueue = DispatchQueue(label: "lhs.updater", qos: .utility)
    private var running = false
    private var session: URLSession!

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
    }

    // MARK: - 目录

    var documentsDir: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var gameDir: URL {
        documentsDir.appendingPathComponent("game", isDirectory: true)
    }

    func releaseDir(_ release: String) -> URL {
        gameDir.appendingPathComponent("releases", isDirectory: true)
            .appendingPathComponent(release, isDirectory: true)
    }

    /// 已经装好的版本（Documents/game/current.json）
    func installedRelease() -> String? {
        let pointer = gameDir.appendingPathComponent("current.json")
        guard let data = try? Data(contentsOf: pointer),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let release = json["release"] as? String else { return nil }
        return release
    }

    func isReady() -> Bool {
        guard let release = installedRelease() else { return false }
        let index = releaseDir(release).appendingPathComponent("index.html")
        return fileManager.fileExists(atPath: index.path)
    }

    // MARK: - 主流程

    func start(force: Bool,
               stage: @escaping (String, Double) -> Void,
               completion: @escaping (Result<String, Error>) -> Void) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.running else { return }
            self.running = true
            defer { self.running = false }

            do {
                let release = try self.run(force: force, stage: stage)
                DispatchQueue.main.async { completion(.success(release)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func run(force: Bool, stage: @escaping (String, Double) -> Void) throws -> String {
        try fileManager.createDirectory(at: gameDir, withIntermediateDirectories: true)

        stage("检查版本", 0)
        let pointerText = try fetchText("\(Updater.sdkBase)/game/current.json")
        guard let pointerData = pointerText.data(using: .utf8),
              let pointer = try? JSONSerialization.jsonObject(with: pointerData) as? [String: Any],
              let release = pointer["release"] as? String,
              release.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil else {
            throw UpdaterError.message("版本信息无效")
        }
        let expectedManifestSHA = (pointer["manifestSHA256"] as? String) ?? ""

        let installed = installedRelease()
        if !force, installed == release, isReady() {
            stage("已是最新", 1)
            return release
        }

        // 清单
        stage("读取更新清单", 0.01)
        let manifestText = try fetchText("\(Updater.sdkBase)/game/releases/\(release)/release.json")
        guard let manifestData = manifestText.data(using: .utf8) else {
            throw UpdaterError.message("清单无法解析")
        }
        if !expectedManifestSHA.isEmpty {
            let actual = Updater.sha256Hex(manifestData)
            guard actual == expectedManifestSHA else {
                throw UpdaterError.message("清单校验失败，请重试")
            }
        }
        guard let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              let shaMap = manifest["sha256"] as? [String: String],
              let sizeMap = manifest["sizes"] as? [String: Int64] else {
            throw UpdaterError.message("清单格式不对")
        }

        let targetDir = releaseDir(release)
        try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)

        // 先落清单，重进时能对比
        try manifestData.write(to: targetDir.appendingPathComponent("release.json"), options: .atomic)

        let paths = shaMap.keys.sorted()
        let total = paths.count
        var missing: [String] = []
        missing.reserveCapacity(1024)
        for path in paths {
            let dest = targetDir.appendingPathComponent(path)
            let expectedSize = sizeMap[path] ?? -1
            if let attrs = try? fileManager.attributesOfItem(atPath: dest.path),
               let size = attrs[.size] as? Int64,
               expectedSize < 0 || size == expectedSize {
                continue
            }
            missing.append(path)
        }

        if missing.isEmpty {
            try finalize(release: release)
            stage("已是最新", 1)
            return release
        }

        // 并发下载（6 路）
        let lock = NSLock()
        var completed = 0
        var firstError: Error?
        let alreadyDone = total - missing.count
        let group = DispatchGroup()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 6

        stage("下载资源 0/\(missing.count)", Double(alreadyDone) / Double(max(total, 1)))

        for path in missing {
            group.enter()
            queue.addOperation { [weak self] in
                guard let self = self else { group.leave(); return }
                lock.lock()
                let shouldSkip = firstError != nil
                lock.unlock()
                if !shouldSkip {
                    do {
                        try self.downloadFile(path: path, sha: shaMap[path] ?? "",
                                               release: release, into: targetDir)
                    } catch {
                        lock.lock()
                        if firstError == nil { firstError = error }
                        lock.unlock()
                    }
                }
                lock.lock()
                completed += 1
                let nowCompleted = completed
                lock.unlock()

                let ratio = Double(alreadyDone + nowCompleted) / Double(max(total, 1))
                stage("下载资源 \(nowCompleted)/\(missing.count)", ratio)
                group.leave()
            }
        }
        group.wait()

        if let error = firstError { throw error }

        try finalize(release: release)
        stage("资源就绪", 1)
        return release
    }

    private func downloadFile(path: String, sha: String, release: String, into dir: URL) throws {
        let dest = dir.appendingPathComponent(path)
        try fileManager.createDirectory(at: dest.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
        let remote = try url(for: path, release: release)
        let data = try fetchData(remote)

        if !sha.isEmpty {
            let actual = Updater.sha256Hex(data)
            guard actual == sha else {
                throw UpdaterError.message("文件校验失败：\(path)")
            }
        }
        try data.write(to: dest, options: .atomic)
    }

    private func url(for path: String, release: String) throws -> URL {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let encoded = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
            .joined(separator: "/")
        guard let url = URL(string: "\(Updater.sdkBase)/game/releases/\(release)/\(encoded)") else {
            throw UpdaterError.message("地址无效：\(path)")
        }
        return url
    }

    /// 写 current.json 和入口页（入口页跟原包 assets/game/index.html 行为一致：读版本再跳）
    private func finalize(release: String) throws {
        let pointer = ["release": release]
        let pointerData = try JSONSerialization.data(withJSONObject: pointer, options: [])
        try pointerData.write(to: gameDir.appendingPathComponent("current.json"), options: .atomic)

        let html = """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <title>灵画师</title>
        <style>body{margin:0;background:#171c27;color:#eee;font:17px system-ui;min-height:100vh;display:grid;place-items:center}</style>
        </head><body>
        <script>
        (function () {
          var release = \(Updater.jsString(release));
          var next = new URL('./releases/' + release + '/index.html', location.href);
          next.search = location.search;
          location.replace(next.href);
        })();
        </script></body></html>
        """
        try Data(html.utf8).write(to: gameDir.appendingPathComponent("index.html"), options: .atomic)
    }

    // MARK: - 网络

    private func fetchText(_ urlString: String) throws -> String {
        guard let url = URL(string: urlString) else {
            throw UpdaterError.message("地址无效")
        }
        let data = try fetchData(url, cacheBusting: true)
        guard let text = String(data: data, encoding: .utf8) else {
            throw UpdaterError.message("内容不是文本")
        }
        return text
    }

    private func fetchData(_ url: URL, cacheBusting: Bool = false) throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if cacheBusting {
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        }

        var result: Result<Data, Error>?
        let sem = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            defer { sem.signal() }
            if let error = error {
                result = .failure(error)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                result = .failure(UpdaterError.message("响应异常"))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                result = .failure(UpdaterError.message("HTTP \(http.statusCode)"))
                return
            }
            result = .success(data ?? Data())
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 300)

        guard let outcome = result else {
            task.cancel()
            throw UpdaterError.message("下载超时")
        }
        switch outcome {
        case .success(let data): return data
        case .failure(let error): throw error
        }
    }

    // MARK: - 工具

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func jsString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        return "'\(escaped)'"
    }
}

enum UpdaterError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

