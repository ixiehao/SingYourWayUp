import CryptoKit
import Foundation
import SingYourWayUpCore

struct ModelMirror: Sendable {
    let name: String
    let url: URL
}

struct ModelDownload {
    let mirrors: [ModelMirror]
    let size: Int
    let sha256: String
    let sampleSHA256: String

    private static let sampleSize = 128 * 1024
    private static let chunkSize = 8 * 1024 * 1024
    private static let concurrentRanges = 8
    private static let blockRetries = 2

    func fetch(to staging: URL, progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        progress("正在测试下载线路", 0)
        let ranked = await withTaskGroup(of: Probe.self, returning: [Probe].self) { group in
            for mirror in mirrors {
                group.addTask { await probe(mirror) }
            }
            var results: [Probe] = []
            for await result in group { results.append(result) }
            return results.filter { $0.seconds != nil }.sorted {
                ($0.seconds ?? .infinity) < ($1.seconds ?? .infinity)
            }
        }
        try Task.checkCancellation()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        // Range chunks share the link across eight connections; a fixed 45 s total
        // resource timeout aborts slow but healthy downloads. Failed blocks are
        // retried individually inside fetchRanges instead.
        configuration.timeoutIntervalForResource = 30 * 60
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = Self.concurrentRanges
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let verifiedRoutes = ranked.map(\.mirror)
        let prioritized = verifiedRoutes + mirrors.filter { mirror in !verifiedRoutes.contains { $0.url == mirror.url } }
        var lastError: Error = URLError(.cannotConnectToHost)
        if !ranked.isEmpty {
            do {
                progress("下载模型 · \(ranked[0].mirror.name)", 0)
                // Retry the responsive mirrors for a failed block before abandoning earlier blocks.
                try await fetchRanges(prioritized + verifiedRoutes, session: session, staging: staging, progress: progress)
                try verify(staging, progress: progress)
                return
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }

        // A server may support a full download while rejecting range requests.
        let full = URLSession(configuration: configuration)
        defer { full.invalidateAndCancel() }
        for mirror in prioritized {
            try Task.checkCancellation()
            progress("下载模型 · \(mirror.name)", 0)
            do {
                let delegate = ModelDownloadProgress { received in
                    progress("下载模型 · \(mirror.name)", min(0.98, Double(received) / Double(size)))
                }
                let (file, response) = try await full.download(from: mirror.url, delegate: delegate)
                defer { try? FileManager.default.removeItem(at: file) }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.scheme == "https" || http.url?.host == "127.0.0.1" else { throw URLError(.badServerResponse) }
                try verify(file, progress: progress)
                if FileManager.default.fileExists(atPath: staging.path) {
                    try FileManager.default.removeItem(at: staging)
                }
                try FileManager.default.copyItem(at: file, to: staging)
                return
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }

    private struct Probe: Sendable {
        let mirror: ModelMirror
        let seconds: Double?
    }

    private func probe(_ mirror: ModelMirror) async -> Probe {
        let count = min(size, Self.sampleSize)
        var request = URLRequest(url: mirror.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 7)
        request.setValue("bytes=0-\(count - 1)", forHTTPHeaderField: "Range")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 9
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: ModelDownloadProgress(range: "bytes=0-\(count - 1)") { _ in })
            guard valid(response, offset: 0, count: count) else { return Probe(mirror: mirror, seconds: nil) }
            var sample = Data()
            sample.reserveCapacity(count)
            for try await byte in bytes {
                sample.append(byte)
                if sample.count == count { break }
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let digest = SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined()
            guard sample.count == count, digest == sampleSHA256 else { return Probe(mirror: mirror, seconds: nil) }
            return Probe(mirror: mirror, seconds: elapsed)
        } catch {
            return Probe(mirror: mirror, seconds: nil)
        }
    }

    private func fetchRanges(_ candidates: [ModelMirror], session: URLSession, staging: URL,
                             progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        try Data().write(to: staging)
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        let offsets = Array(stride(from: 0, to: size, by: Self.chunkSize))
        var pending = offsets
        var received = 0
        var lastError: Error = URLError(.cannotConnectToHost)
        for attempt in 0...Self.blockRetries {
            try Task.checkCancellation()
            var failed: [Int] = []
            try await withThrowingTaskGroup(of: (Int, Result<(Int, Data, String), Error>).self) { group in
                let initial = min(Self.concurrentRanges, pending.count)
                var next = initial
                for offset in pending.prefix(initial) {
                    group.addTask {
                        do { return (offset, .success(try await block(at: offset, in: session, routes: candidates))) }
                        catch { return (offset, .failure(error)) }
                    }
                }
                for try await (offset, result) in group {
                    try Task.checkCancellation()
                    switch result {
                    case let .success((written, data, mirror)):
                        try output.seek(toOffset: UInt64(written))
                        try output.write(contentsOf: data)
                        received += data.count
                        progress("下载模型 · \(mirror)", min(0.98, Double(received) / Double(size)))
                    case let .failure(error):
                        failed.append(offset)
                        lastError = error
                    }
                    if next < pending.count {
                        let following = pending[next]
                        next += 1
                        group.addTask {
                            do { return (following, .success(try await block(at: following, in: session, routes: candidates))) }
                            catch { return (following, .failure(error)) }
                        }
                    }
                }
            }
            if failed.isEmpty {
                try output.synchronize()
                return
            }
            // Retry only the blocks that failed; verified blocks stay in the staging file.
            pending = failed.sorted()
            if attempt < Self.blockRetries { try await Task.sleep(for: .seconds(attempt + 1)) }
        }
        throw lastError
    }

    private func block(at offset: Int, in session: URLSession, routes: [ModelMirror]) async throws -> (Int, Data, String) {
        let count = min(size - offset, Self.chunkSize)
        let (data, mirror) = try await fetchRange(offset: offset, count: count, routes: routes, session: session)
        return (offset, data, mirror)
    }

    private func fetchRange(offset: Int, count: Int, routes: [ModelMirror],
                            session: URLSession) async throws -> (Data, String) {
        var lastError: Error = URLError(.cannotConnectToHost)
        let range = "bytes=\(offset)-\(offset + count - 1)"
        for mirror in routes {
            try Task.checkCancellation()
            guard var url = URLComponents(url: mirror.url, resolvingAgainstBaseURL: false) else { continue }
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "part", value: String(offset))]
            guard let rangeURL = url.url else { continue }
            var request = URLRequest(url: rangeURL, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue(range, forHTTPHeaderField: "Range")
            do {
                let delegate = ModelDownloadProgress(range: range) { _ in }
                let (file, response) = try await session.download(for: request, delegate: delegate)
                defer { try? FileManager.default.removeItem(at: file) }
                guard valid(response, offset: offset, count: count),
                      try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == count
                else { throw URLError(.badServerResponse) }
                return (try Data(contentsOf: file), mirror.name)
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }

    private func valid(_ response: URLResponse, offset: Int, count: Int) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              http.url?.scheme == "https" || http.url?.host == "127.0.0.1" else { return false }
        return http.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(offset + count - 1)/\(size)"
    }

    private func verify(_ file: URL, progress: @Sendable (LocalizedStringResource, Double) -> Void) throws {
        progress("正在校验模型", 0.99)
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == size,
              try AudioFeatures.fingerprint(file) == sha256 else { throw AlignmentError.modelDamaged }
    }
}

private final class ModelDownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let range: String?
    private let report: @Sendable (Int) -> Void

    init(range: String? = nil, report: @escaping @Sendable (Int) -> Void) {
        self.range = range
        self.report = report
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme == "https" || request.url?.host == "127.0.0.1" else {
            completionHandler(nil)
            return
        }
        var redirected = request
        if let range { redirected.setValue(range, forHTTPHeaderField: "Range") }
        completionHandler(redirected)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(Int(totalBytesWritten))
    }
}
