import AVFoundation
import Foundation
import SingYourWayUpCore

enum AudioImport {
    private enum ImportError: LocalizedFailure {
        case helperMissing(String), invalidAudio(String), insufficientSpace(String), decodeTimedOut(String)

        var presentationText: LocalizedStringResource {
            switch self {
            case let .helperMissing(format): return "此构建缺少 \(format) 导入组件。"
            case let .invalidAudio(format): return "无法从此 \(format) 文件读取音频。请核对文件是否完整。"
            case let .insufficientSpace(format): return "缓存目录的剩余磁盘空间不足，无法解码此 \(format) 文件。请清理空间后重试。"
            case let .decodeTimedOut(format): return "转换 \(format) 音频超时。请确认文件完整后重试。"
            }
        }
    }

    static let extensions = ["mp3", "flac", "ncm", "wma", "ape", "m4a", "aac", "wav", "aiff", "aif", "caf"]
    private static let decodedExtensions = ["ncm", "wma", "ape"]
    private static let outputExtensions = ["mp3", "flac", "m4a"]

    static var ffmpeg: URL? { decoder(name: "ffmpeg", setting: "SINGYOURWAYUP_FFMPEG") }
    private static var ncmdump: URL? { decoder(name: "ncmdump", setting: "SINGYOURWAYUP_NCMDUMP") }

    /// A readable original alone is insufficient: older NCM caches may outlive the
    /// optional decoder, and the file at the saved path may have been replaced.
    static func canRebuildDecodedCopy(of song: Song, cache: URL) -> Bool {
        guard let source = song.sourceAudioURL,
              DecodedAudioCache.entryName(containing: source.resolvingSymlinksInPath(),
                                          in: cache.resolvingSymlinksInPath()) == nil,
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              FileManager.default.isReadableFile(atPath: source.path) else { return false }
        let format = source.pathExtension.lowercased()
        if format == "ncm" {
            guard ncmdump != nil else { return false }
        } else if decodedExtensions.contains(format) {
            guard ffmpeg != nil else { return false }
        } else {
            guard playable(source) || (format == "mp3" && hasMP4Header(source)) else { return false }
        }
        return (try? AudioFeatures.fingerprint(source)) == song.id
    }

    /// Batch calibration uses the same fingerprint and decode path as relinking.
    static func prepareForAlignment(_ song: Song, cache: URL) async throws -> URL {
        if FileManager.default.isReadableFile(atPath: song.audioURL.path) {
            DecodedAudioCache.markUsed(song.audioURL, in: cache)
            return song.audioURL
        }
        guard let original = song.sourceAudioURL else { return song.audioURL }
        guard try AudioFeatures.fingerprint(original) == song.id else { throw CocoaError(.fileReadCorruptFile) }
        return try await prepare(original, fingerprint: song.id, cache: cache)
    }

    static func prepare(_ source: URL, fingerprint: String, cache: URL) async throws -> URL {
        let format = source.pathExtension.lowercased()
        let mislabeledMP4 = format == "mp3" && !playable(source) && hasMP4Header(source)
        guard mislabeledMP4 || decodedExtensions.contains(format) else { return source }
        let directory = cache.appending(path: fingerprint, directoryHint: .isDirectory)
        for codec in outputExtensions {
            let file = directory.appending(path: "audio.\(codec)")
            if playable(file) {
                // Mark the entry as recently used for the startup capacity eviction.
                DecodedAudioCache.markUsed(file, in: cache)
                return file
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let sourceSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        let estimate = max(sourceSize * 4, 128 * 1024 * 1024)
        if let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, capacity < estimate {
            throw ImportError.insufficientSpace(format.uppercased())
        }
        let temporary = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        if mislabeledMP4 {
            try FileManager.default.copyItem(at: source, to: temporary.appending(path: "audio.m4a"))
        } else {
            try await decode(source, format: format, to: temporary)
        }
        try Task.checkCancellation()
        let output = try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)
            .filter { outputExtensions.contains($0.pathExtension.lowercased()) }
        guard output.count == 1, let decoded = output.first, playable(decoded) else {
            throw ImportError.invalidAudio(format.uppercased())
        }
        let destination = directory.appending(path: "audio.\(decoded.pathExtension.lowercased())")
        if FileManager.default.fileExists(atPath: destination.path) {
            if playable(destination) { return destination }
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: decoded)
        } else {
            do { try FileManager.default.moveItem(at: decoded, to: destination) }
            catch {
                guard playable(destination) else { throw error }
            }
        }
        return destination
    }

    private static func hasMP4Header(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 8), header.count == 8 else { return false }
        return header.dropFirst(4).elementsEqual("ftyp".utf8)
    }

    private static func decode(_ source: URL, format: String, to directory: URL) async throws {
        let isNCM = format == "ncm"
        guard let helper = isNCM ? ncmdump : ffmpeg else {
            throw ImportError.helperMissing(format.uppercased())
        }
        let arguments = isNCM
            ? [source.path, "-o", directory.path]
            : ["-nostdin", "-v", "error", "-i", source.path, "-map", "0:a:0", "-map_metadata", "-1", "-c:a", "flac",
               directory.appending(path: "audio.flac").path]
        do {
            try await LocalProcess().run(executable: helper, args: arguments, timeout: 600)
        } catch {
            try Task.checkCancellation()
            if case LocalProcessError.timedOut = error { throw ImportError.decodeTimedOut(format.uppercased()) }
            throw ImportError.invalidAudio(format.uppercased())
        }
    }

    private static func decoder(name: String, setting: String) -> URL? {
        var paths = [Bundle.main.bundleURL.appending(path: "Contents/Helpers/\(name)")]
        if let configured = ApplicationIdentity.environment[setting] {
            paths.insert(URL(fileURLWithPath: configured), at: 0)
        }
        if name == "ffmpeg" {
            paths += ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].map { URL(fileURLWithPath: $0) }
        }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func playable(_ file: URL) -> Bool {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let input = try? AVAudioFile(forReading: file) else { return false }
        return input.length > 0 && input.processingFormat.sampleRate > 0
    }
}
