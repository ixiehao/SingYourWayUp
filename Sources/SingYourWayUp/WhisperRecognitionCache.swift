import CryptoKit
import Foundation
import SingYourWayUpCore

/// Stores relative recognition anchors, without retaining audio or practice edits.
actor WhisperRecognitionCache {
    // A one-byte hash prefix divides the cache into 256 buckets, for at most 128 MiB.
    private static let bucketCapacity = 512 * 1024
    private let directory: URL
    private let engine: String

    init(directory: URL, helperDigest: String, modelDigest: String) {
        self.directory = directory
        self.engine = "1\n\(helperDigest)\n\(modelDigest)"
    }

    func load(audioDigest: String, options: [String]) -> [SpeechAnchor]? {
        let url = entry(audioDigest: audioDigest, options: options)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.bucketCapacity,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([SpeechAnchor].self, from: data)
    }

    func save(_ anchors: [SpeechAnchor], audioDigest: String, options: [String]) {
        guard let data = try? JSONEncoder().encode(anchors), data.count <= Self.bucketCapacity else { return }
        let url = entry(audioDigest: audioDigest, options: options)
        let bucket = url.deletingLastPathComponent()
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: bucket, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            let siblings = try manager.contentsOfDirectory(at: bucket, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            let entries = siblings.filter { $0 != url && $0.pathExtension == "json" }.compactMap { file -> (URL, Int, Date)? in
                guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                      let size = info.fileSize else { return nil }
                return (file, size, info.contentModificationDate ?? .distantPast)
            }
            var bytes = entries.reduce(data.count) { $0 + $1.1 }
            for (old, size, _) in entries.sorted(by: { $0.2 < $1.2 }) where bytes > Self.bucketCapacity {
                try manager.removeItem(at: old)
                bytes -= size
            }
            try data.write(to: url, options: .atomic)
        } catch {
            // A full disk or unavailable cache must not stop calibration.
        }
    }

    private func entry(audioDigest: String, options: [String]) -> URL {
        let key = ([engine, audioDigest] + options).joined(separator: "\n")
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: String(digest.prefix(2)), directoryHint: .isDirectory)
            .appending(path: digest + ".json")
    }
}
