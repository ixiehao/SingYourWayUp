import Foundation
import SingYourWayUpCore

/// Keeps the on-disk copies of decoded external audio (`DecodedAudio/<fingerprint>/audio.*`)
/// within a size budget. Only plain child directories of the cache root are considered;
/// symlinks and unknown files are left untouched.
enum DecodedAudioCache {
    /// Decoded copies of NCM/WMA/APE tracks are large, so keep at most 1 GiB of them.
    static let defaultLimitBytes: Int64 = 1024 * 1024 * 1024
    static let limitEnvironmentKey = "SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB"

    struct Eviction: Equatable {
        var removed: [String] = []
        var removedBytes: Int64 = 0
        var remainingBytes: Int64 = 0
    }

    /// Reads the optional `SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB` diagnostic override.
    static func configuredLimit(environment: [String: String] = ApplicationIdentity.environment) -> Int64 {
        guard let raw = environment[limitEnvironmentKey]?.trimmingCharacters(in: .whitespaces),
              let megabytes = Int64(raw), megabytes > 0 else { return defaultLimitBytes }
        let (bytes, overflow) = megabytes.multipliedReportingOverflow(by: 1024 * 1024)
        return overflow ? defaultLimitBytes : bytes
    }

    /// Returns the direct cache entry containing a stored file, if any.
    static func entryName(containing file: URL, in cache: URL) -> String? {
        let prefix = cache.standardizedFileURL.path + "/"
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/").first.map(String.init)
    }

    /// A stored URL may use an alias outside the profile or a symlink inside
    /// an entry. Protect both the recorded entry and the physical target.
    static func entryNames(containing file: URL, in cache: URL) -> Set<String> {
        Set([
            entryName(containing: file, in: cache),
            entryName(containing: file.resolvingSymlinksInPath(), in: cache.resolvingSymlinksInPath()),
        ].compactMap { $0 })
    }

    private static func isPlainDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink == false
    }

    private static func entryURL(named name: String, in cache: URL) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              isPlainDirectory(cache) else { return nil }
        let entry = cache.appending(path: name, directoryHint: .isDirectory)
        return isPlainDirectory(entry) ? entry : nil
    }

    /// Update recency when a decoded file is opened through any playback or analysis path.
    static func markUsed(_ file: URL, in cache: URL) {
        guard isPlainDirectory(cache) else { return }
        for name in entryNames(containing: file, in: cache) {
            guard let entry = entryURL(named: name, in: cache) else { continue }
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: entry.path)
        }
    }

    static func removeEntry(named name: String, in cache: URL) {
        guard let entry = entryURL(named: name, in: cache) else { return }
        try? FileManager.default.removeItem(at: entry)
    }

    /// Removes entries outside `keeping`, oldest first, until the cache fits.
    /// The additional eligibility check runs only for candidates needed to meet the budget.
    @discardableResult
    static func evict(in cache: URL, keeping: Set<String>, limitBytes: Int64,
                      canRemove: (String) -> Bool = { _ in true }) -> Eviction {
        var result = Eviction()
        let manager = FileManager.default
        guard isPlainDirectory(cache) else { return result }
        let root = cache.standardizedFileURL
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let children = try? manager.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys),
                                                             options: [.skipsHiddenFiles]) else { return result }
        var entries: [(name: String, url: URL, bytes: Int64, modified: Date, kept: Bool)] = []
        for child in children {
            let name = child.lastPathComponent
            guard !name.isEmpty, name != ".", name != "..", URL(fileURLWithPath: name).lastPathComponent == name,
                  child.standardizedFileURL.deletingLastPathComponent() == root,
                  let info = try? child.resourceValues(forKeys: keys),
                  info.isDirectory == true, info.isSymbolicLink != true else { continue }
            let bytes = size(of: child)
            entries.append((name, child, bytes, info.contentModificationDate ?? .distantPast, keeping.contains(name)))
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > limitBytes else {
            result.remainingBytes = total
            return result
        }
        // Oldest entries go first; reopened caches are touched so they count as recent.
        for entry in entries.filter({ !$0.kept }).sorted(by: { $0.modified < $1.modified }) {
            guard total > limitBytes else { break }
            guard canRemove(entry.name), entryURL(named: entry.name, in: cache) != nil else { continue }
            do {
                try manager.removeItem(at: entry.url)
                total -= entry.bytes
                result.removed.append(entry.name)
                result.removedBytes += entry.bytes
            } catch {
                // Leave the entry in place; a later launch can retry.
            }
        }
        result.remainingBytes = total
        return result
    }

    private static func size(of entry: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: entry, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var bytes: Int64 = 0
        for case let file as URL in enumerator {
            guard let info = try? file.resourceValues(forKeys: keys) else { continue }
            if info.isSymbolicLink == true {
                if info.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { continue }
            bytes += Int64(size)
        }
        return bytes
    }
}
