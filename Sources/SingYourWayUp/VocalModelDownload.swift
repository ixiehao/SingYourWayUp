import CoreML
import Foundation
import SingYourWayUpCore

/// The Core ML conversion of Deezer Research's MIT-licensed Spleeter 2stems weights.
enum VocalModelDownload {
    private static let revision = "b1ae6a0b706d2843d658a800852471eb3810c852"
    private static let repository = "ark-tech/spleeter-2stems-coreml"
    static let source = URL(string: "https://huggingface.co/\(repository)/tree/\(revision)")!
    static let license = URL(string: "https://doi.org/10.21105/joss.02154")!
    static let installedName = "Spleeter2StemsVocalMask-F1536-fp16.mlmodelc"
    private static let basePath = "\(repository)/resolve/\(revision)/\(installedName)"

    struct Part {
        let path: String
        let size: Int
        let hash: String
        let sample: String

        init(_ path: String, _ size: Int, _ hash: String, sample: String? = nil) {
            self.path = path
            self.size = size
            self.hash = hash
            self.sample = sample ?? hash
        }
    }

    static let parts: [Part] = [
        .init("analytics/coremldata.bin", 243, "d741cc780bea523edda9a67bd3751d1b76d157ba7b3fb901f83d2d52f8f43fa2"),
        .init("coremldata.bin", 518, "8ea511a323fec5b261ec106e9a6ff8c3d8ba58b1b463822cbf74be179945d6cf"),
        .init("metadata.json", 2158, "cc2c3be29b92eeab6faba7a6a58c19c100e85cb92c59e4dc5a6a5a0ab760e040"),
        .init("model.mil", 108961, "2010d10c4f49e1dedb623a55597dc27f2b6534acff92b25b92ed0f74fb5f373b"),
        .init("weights/weight.bin", 39302336, "f511e2c558185481ff847e2f2bc34aee38a29af0ef73140eb4dced5c18192d6a",
              sample: "2f879dacd16c8d6c712fe5fc47d687cbd2eac40bb55e41576165de4fb4c78ba8")
    ]

    private static func destination(in profile: URL) -> URL {
        DependencyPaths.installed(in: profile).appending(path: installedName, directoryHint: .isDirectory)
    }

    static func installedModel(in profile: URL) -> URL? {
        let model = destination(in: profile)
        for part in parts {
            let file = model.appending(path: part.path)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, values.fileSize == part.size else { return nil }
        }
        return model
    }

    static func calibrationFiles(in model: URL) -> [URL] {
        parts.map { model.appending(path: $0.path) }
    }

    /// Confirms every model file matches its pinned size and SHA-256. The layout
    /// check in `installedModel(in:)` only compares sizes, so a damaged file with
    /// the expected length would otherwise reach Core ML, which aborts while
    /// parsing a broken architecture file instead of throwing an error.
    static func isIntact(_ model: URL) -> Bool {
        parts.allSatisfy { part in
            let file = model.appending(path: part.path)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, values.fileSize == part.size,
                  let digest = try? AudioFeatures.fingerprint(file) else { return false }
            return digest == part.hash
        }
    }

    static func install(in profile: URL,
                        hosts: [(String, String)] = [("Hugging Face", "https://huggingface.co/"), ("HF Mirror", "https://hf-mirror.com/")],
                        progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        let fm = FileManager.default
        let parent = DependencyPaths.installed(in: profile)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".vocal-incoming-\(UUID().uuidString)", directoryHint: .isDirectory)
        let previous = parent.appending(path: ".vocal-previous-\(UUID().uuidString)", directoryHint: .isDirectory)
        let package = stage.appending(path: installedName, directoryHint: .isDirectory)
        let destination = destination(in: profile)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let total = Double(parts.reduce(0) { $0 + $1.size })
        var completed = 0.0
        for part in parts {
            try Task.checkCancellation()
            let target = package.appending(path: part.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let urls = hosts.compactMap { name, host in
                URL(string: host + basePath + "/" + part.path + "?download=true").map { ModelMirror(name: name, url: $0) }
            }
            let download = ModelDownload(mirrors: urls, size: part.size, sha256: part.hash, sampleSHA256: part.sample)
            let earlier = completed
            try await download.fetch(to: target) { detail, fraction in
                progress(detail, min(0.94, (earlier + Double(part.size) * fraction) / total * 0.94))
            }
            completed += Double(part.size)
        }
        try Task.checkCancellation()
        progress("正在检查人声模型", 0.95)
        _ = try await AutomaticVocals.loadModel(at: package)
        try Task.checkCancellation()
        let hadPrevious = fm.fileExists(atPath: destination.path)
        if hadPrevious { try fm.moveItem(at: destination, to: previous) }
        do { try fm.moveItem(at: package, to: destination) }
        catch {
            if hadPrevious { try? fm.moveItem(at: previous, to: destination) }
            throw error
        }
        if hadPrevious { try? fm.removeItem(at: previous) }
        progress("人声模型已安装", 1)
    }
}
