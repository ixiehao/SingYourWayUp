import CryptoKit
import Foundation
import SingYourWayUpCore

/// A receipt binds the saved lyric rows to the recording and the inference setup that produced them.
actor LibraryCalibrationReuse {
    struct SavedCalibration {
        let automaticReviewUnchanged: Bool
    }

    struct Recording: Equatable, Sendable {
        let original: String
        let decoded: String
        let inference: [String]
        let reviewDictionary: String?
    }

    private struct FileStamp: Equatable {
        let size: UInt64
        let modified: Date
        let inode: UInt64
        let volume: UInt64

        init?(_ url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date,
                  let inode = values[.systemFileNumber] as? NSNumber,
                  let volume = values[.systemNumber] as? NSNumber else { return nil }
            self.size = size.uint64Value
            self.modified = modified
            self.inode = inode.uint64Value
            self.volume = volume.uint64Value
        }
    }

    private struct Receipt: Encodable {
        let schema = 1
        let timingVersion = LocalAnalysis.timingVersion
        let recording: String
        let decodedAudio: String
        let inference: [String]
        let duration: Double
        let language: SongLanguage
        let detectedLanguage: SongLanguage?
        let layout: Int?
        let lyrics: Lyrics?
        let rows: [Phrase]
    }

    let keepSaved: Bool
    private let inferenceFiles: [URL]
    private let automaticVocalFiles: [URL]
    private let readingDictionary: URL?
    private let cpuOnly: Bool
    private var configurationHashes: [URL: (FileStamp, String)] = [:]

    init(tools: WhisperTools, keepSaved: Bool) {
        self.init(inferenceFiles: [tools.helper, tools.model],
                  automaticVocalFiles: AutomaticVocals.modelURL.map(VocalModelDownload.calibrationFiles(in:)) ?? [],
                  readingDictionary: JapaneseReading.dictionaryURL,
                  cpuOnly: ApplicationIdentity.environment["SINGYOURWAYUP_WHISPER_CPU"] == "1", keepSaved: keepSaved)
    }

    init(inferenceFiles: [URL], automaticVocalFiles: [URL] = [], readingDictionary: URL? = nil, cpuOnly: Bool = false,
         keepSaved: Bool = true) {
        self.inferenceFiles = inferenceFiles
        self.automaticVocalFiles = automaticVocalFiles
        self.readingDictionary = readingDictionary
        self.cpuOnly = cpuOnly
        self.keepSaved = keepSaved
    }

    func recording(for song: Song) throws -> Recording? {
        guard FileManager.default.isReadableFile(atPath: song.originalAudioURL.path) else { return nil }
        let original = try AudioFeatures.fingerprint(song.originalAudioURL)
        guard original == song.id else { throw CocoaError(.fileReadCorruptFile) }
        guard FileManager.default.isReadableFile(atPath: song.audioURL.path) else { return nil }
        let decoded = song.sourceAudioURL == nil ? original : try AudioFeatures.fingerprint(song.audioURL)
        var inference = [cpuOnly ? "cpu" : "gpu"]
        for file in inferenceFiles {
            guard let hash = try configurationHash(file) else { return nil }
            inference.append(hash)
        }
        if let vocal = song.vocalReferenceURL {
            inference += ["reference", try AudioFeatures.fingerprint(vocal)]
        } else {
            inference.append(automaticVocalFiles.isEmpty ? "mix" : "separated")
            for file in automaticVocalFiles {
                guard let hash = try configurationHash(file) else { return nil }
                inference.append(hash)
            }
        }
        let reviewDictionary: String?
        if let readingDictionary, FileManager.default.fileExists(atPath: readingDictionary.path) {
            reviewDictionary = try? configurationHash(readingDictionary)
            try Task.checkCancellation()
        } else {
            reviewDictionary = "none"
        }
        return Recording(original: original, decoded: decoded, inference: inference, reviewDictionary: reviewDictionary)
    }

    private func configurationHash(_ file: URL) throws -> String? {
        guard let before = FileStamp(file) else { return nil }
        if let cached = configurationHashes[file], cached.0 == before { return cached.1 }
        let hash = try AudioFeatures.fingerprint(file)
        guard FileStamp(file) == before else { return nil }
        configurationHashes[file] = (before, hash)
        return hash
    }

    static func sidecar(for song: Song) -> Data? {
        let url = CalibratedLRC.destination(for: song)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 8 * 1024 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }

    nonisolated func accepts(_ song: Song, recording: Recording, sidecar: Data?) -> Bool {
        savedCalibration(song, recording: recording, sidecar: sidecar) != nil
    }

    nonisolated func savedCalibration(_ song: Song, recording: Recording, sidecar: Data?,
                                     reviewOnly: Bool = false) -> SavedCalibration? {
        guard (keepSaved || reviewOnly), song.pendingCalibrationWrite == nil,
              song.phrases.contains(where: { $0.span?.bounded(by: song.duration) != nil }),
              let sidecar, CalibratedLRC.recordingMatches(sidecar, songID: song.id) == true,
              sidecar == CalibratedLRC.data(for: song) else { return nil }
        if let previous = song.calibrationReceipt {
            guard previous == Self.receipt(for: song, recording: recording) else { return nil }
            let reviewUnchanged = Self.reviewReceipt(for: previous, recording: recording).map {
                $0 == song.unchangedAutomaticReviewReceipt
            } ?? false
            guard !reviewOnly || reviewUnchanged else { return nil }
            return SavedCalibration(automaticReviewUnchanged: reviewUnchanged)
        }
        // Older records have no inference fingerprints. Keep the verified export if it
        // agrees with the library, and leave rerunning it to the explicit full-calibration command.
        guard !reviewOnly, song.vocalReferenceURL == nil else { return nil }
        let hasSavedCalibration: Bool
        if let analysis = song.analysis {
            hasSavedCalibration = analysis.timingVersion == LocalAnalysis.timingVersion &&
                !analysis.backend.hasSuffix(" / vocal separation failed")
                    && !analysis.backend.hasSuffix(" / vocal model damaged")
        } else {
            hasSavedCalibration = song.lyrics?.isCalibratedLRC == true
        }
        return hasSavedCalibration ? SavedCalibration(automaticReviewUnchanged: false) : nil
    }

    static func reviewReceipt(for calibrationReceipt: String, recording: Recording) -> String? {
        // OS audio decoding and Core ML inference can change with a system update.
        recording.reviewDictionary.map {
            "\(ProcessInfo.processInfo.operatingSystemVersionString)/\($0)/\(calibrationReceipt)"
        }
    }

    static func receipt(for song: Song, recording: Recording) -> String? {
        let snapshot = Receipt(recording: recording.original, decodedAudio: recording.decoded, inference: recording.inference,
                               duration: song.duration, language: song.language, detectedLanguage: song.detectedLanguage,
                               layout: song.lyricLayoutVersion, lyrics: song.lyrics, rows: song.phrases)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let encoded = try? encoder.encode(snapshot) else { return nil }
        return SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
    }
}
