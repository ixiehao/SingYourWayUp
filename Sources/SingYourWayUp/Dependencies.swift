import Foundation
import SingYourWayUpCore

enum DependencyInstallError: LocalizedFailure {
    case invalid(String)
    package var presentationText: LocalizedStringResource {
        switch self {
        case .invalid(let name): return "依赖文件不完整或校验失败：\(name)。请重试安装。"
        }
    }
}

enum Dependencies {
    struct FileSpec: Sendable {
        let path: String
        let size: Int
        let hash: String
    }
    static let files: [FileSpec] = [
        .init(path: "whisper-cli", size: 8_125_248, hash: "d18d388e2d9b272aff2d69dbbd689a245fa3e8b597365ba10ad14add12e8808b"),
        .init(path: "JMdict-readings.sqlite", size: 8_814_592, hash: "087f08be6a4bc88eae8772f93b00a5bb7bc8893f45790a262754f12abfb24932"),
    ]
    // The original local build remains valid; new installs use OpenWhispr's
    // pinned macOS binary so users do not need to select a dependency folder.
    static let downloadableWhisper = FileSpec(path: "whisper-cli", size: 2_946_120,
        hash: "cfef8af59eb36ae6d82a7ada4df122131bbff4045dd0998769b428f57a9a80c0")

    static func ready(_ relative: String, in profile: URL) -> Bool {
        let root = DependencyPaths.installed(in: profile).appending(path: "core")
        let selected = files.filter { $0.path == relative || $0.path.hasPrefix(relative + "/") }
        return !selected.isEmpty && selected.allSatisfy {
            let size = try? root.appending(path: $0.path).resourceValues(forKeys: [.fileSizeKey]).fileSize
            return size == $0.size || ($0.path == "whisper-cli" && size == downloadableWhisper.size)
        } && (relative != "whisper-cli" || FileManager.default.isExecutableFile(atPath: root.appending(path: relative).path))
    }

    static func install(from source: URL, in profile: URL,
                        progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) throws {
        let fm = FileManager.default
        let parent = DependencyPaths.installed(in: profile)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".incoming-\(UUID().uuidString)", directoryHint: .isDirectory)
        let previous = parent.appending(path: ".previous-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destination = parent.appending(path: "core")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            progress("校验并安装 · \(file.path)", Double(index) / Double(files.count))
            var from = source
            for component in file.path.split(separator: "/") {
                from.append(path: String(component))
                guard try from.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw DependencyInstallError.invalid(file.path)
                }
            }
            let alternate = file.path == "whisper-cli" ? downloadableWhisper : nil
            let values = try from.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            let expected: FileSpec? = values.fileSize == file.size ? file
                : (values.fileSize == alternate?.size ? alternate : nil)
            guard values.isRegularFile == true, let expected,
                  try AudioFeatures.fingerprint(from) == expected.hash else { throw DependencyInstallError.invalid(file.path) }
            let to = stage.appending(path: file.path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: from, to: to)
            guard try AudioFeatures.fingerprint(to) == expected.hash else { throw DependencyInstallError.invalid(file.path) }
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stage.appending(path: "whisper-cli").path)
        try Task.checkCancellation()
        let hadPrevious = fm.fileExists(atPath: destination.path)
        if hadPrevious { try fm.moveItem(at: destination, to: previous) }
        do { try fm.moveItem(at: stage, to: destination) }
        catch {
            if hadPrevious { try? fm.moveItem(at: previous, to: destination) }
            throw error
        }
        if hadPrevious { try? fm.removeItem(at: previous) }
        progress("依赖已安装", 1)
    }
}
