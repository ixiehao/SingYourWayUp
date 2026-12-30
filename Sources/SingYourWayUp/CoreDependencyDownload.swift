import Foundation
import SingYourWayUpCore

/// Downloads fixed, independently verified artifacts before replacing the current installation.
enum CoreDependencyDownload {
    private static let whisperURL = "https://github.com/sjoerdteunisse/whisper.cpp/releases/download/v1.0.0/whisper-cpp-darwin-arm64.zip"
    private static let dictionaryURL = "https://raw.githubusercontent.com/ixiehao/Yomigoyomi/d9c346af837a85d706579f0ea4d7f4e616bc9384/Resources/JMdict-readings.sqlite"
    private static let dictionary = ModelDownload(
        mirrors: [
            ModelMirror(name: "GitHub", url: URL(string: dictionaryURL)!),
            ModelMirror(name: "jsDelivr", url: URL(string: "https://cdn.jsdelivr.net/gh/ixiehao/Yomigoyomi@d9c346af837a85d706579f0ea4d7f4e616bc9384/Resources/JMdict-readings.sqlite")!)
        ],
        size: 8_814_592,
        sha256: "087f08be6a4bc88eae8772f93b00a5bb7bc8893f45790a262754f12abfb24932",
        sampleSHA256: "78df163118cd64b55f0d37316998cbd709c1abb731a2ddc7512f425c6f02f4ae"
    )

    static func installDictionary(in profile: URL, progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        let fm = FileManager.default
        let directory = DependencyPaths.installed(in: profile).appending(path: "core", directoryHint: .isDirectory)
        let destination = directory.appending(path: "JMdict-readings.sqlite")
        if validDictionary(at: destination) { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(path: ".dictionary-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try await dictionary.fetch(to: staging, progress: progress)
        try Task.checkCancellation()
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: destination) }
    }

    private static func validDictionary(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.isSymbolicLink == false && values?.fileSize == Dependencies.files[1].size &&
            (try? AudioFeatures.fingerprint(url)) == Dependencies.files[1].hash
    }

    static func install(in profile: URL, progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        #if !arch(arm64)
        throw DependencyInstallError.invalid("此依赖包需要 Apple 芯片")
        #else
        let fm = FileManager.default
        let parent = DependencyPaths.installed(in: profile)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        // Keep an already verified local build (including the older 1.9.6
        // helper) instead of silently replacing it with a different version.
        let current = parent.appending(path: "core", directoryHint: .isDirectory)
        if Dependencies.ready("whisper-cli", in: profile), Dependencies.ready("JMdict-readings.sqlite", in: profile) {
            let executable = current.appending(path: "whisper-cli")
            let dictionary = current.appending(path: "JMdict-readings.sqlite")
            let links = try? [executable, dictionary].map { try $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true }
            progress("正在校验已安装的基础组件", 0)
            if links == [false, false],
               let helperHash = try? AudioFeatures.fingerprint(executable),
               [Dependencies.files[0].hash, Dependencies.downloadableWhisper.hash].contains(helperHash),
               (try? AudioFeatures.fingerprint(dictionary)) == Dependencies.files[1].hash {
                try Task.checkCancellation()
                progress("基础组件已安装", 1)
                return
            }
        }
        let stage = parent.appending(path: ".core-download-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }

        let archive = stage.appending(path: "whisper.zip")
        let whisper = ModelDownload(
            mirrors: [
                ModelMirror(name: "GitHub", url: URL(string: whisperURL)!)
            ],
            size: 1_103_195,
            sha256: "d033bd3f590cad50f39957bf86354f87b44394cb001e3f78a7b47264358103e3",
            sampleSHA256: "97079bf08703fe4d46bb67ca73e6a05a1b9ba6bb7973f767780afdc6aa5f3572"
        )
        try await whisper.fetch(to: archive) { message, fraction in
            progress("对齐程序 · \(message)", fraction * 0.12)
        }
        try Task.checkCancellation()

        // The archive itself was checked against a pinned hash before extraction.
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, stage.path]
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationReason == .exit, unzip.terminationStatus == 0 else {
            throw DependencyInstallError.invalid("对齐程序")
        }
        try Task.checkCancellation()
        let executable = stage.appending(path: "whisper-cpp-darwin-arm64")
        guard try executable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]).isRegularFile == true,
              try executable.resourceValues(forKeys: [.fileSizeKey]).fileSize == Dependencies.downloadableWhisper.size,
              try AudioFeatures.fingerprint(executable) == Dependencies.downloadableWhisper.hash else {
            throw DependencyInstallError.invalid("对齐程序")
        }
        try fm.moveItem(at: executable, to: stage.appending(path: "whisper-cli"))

        let existingDictionary = current.appending(path: "JMdict-readings.sqlite")
        let stagedDictionary = stage.appending(path: "JMdict-readings.sqlite")
        if validDictionary(at: existingDictionary) { try fm.copyItem(at: existingDictionary, to: stagedDictionary) }
        else {
            try await dictionary.fetch(to: stagedDictionary) { message, fraction in
                progress("日语词典 · \(message)", 0.12 + fraction * 0.76)
            }
        }
        try Task.checkCancellation()
        try Dependencies.install(from: stage, in: profile) { message, fraction in
            progress(message, 0.88 + fraction * 0.12)
        }
        #endif
    }
}
