import Foundation
import SingYourWayUpCore

enum CalibrationPersistence {
    case saved, libraryOnly, failed
}

struct LibraryAlignmentProgress {
    let total: Int
    var finished = 0
    var songID: String?
    var title: String?
    var fraction = 0.0
    var stopping = false

    var value: Double { Double(finished) + fraction }
}

struct LibraryAlignmentReport: Identifiable {
    enum Scope: Equatable {
        case batch, review, supplement
    }

    struct Detail: Identifiable {
        enum Outcome {
            case noLyrics, noAudio, manual, changed, sidecarChanged, failed(LocalizedStringResource), libraryOnly, mixedFallback, unconfirmedLyrics
        }

        let id: String
        let title: String
        let outcome: Outcome
    }

    let id = UUID()
    let total: Int
    var finished = 0
    var saved = 0
    var reused = 0
    var skipped = 0
    var failed = 0
    var reviewLines = 0
    var stopped = false
    var scope: Scope = .batch
    var failedSongIDs: Set<String> = []
    var reviewSongIDs: Set<String> = []
    var details: [Detail] = []
}

struct LibraryAlignmentCompletion {
    let report: LibraryAlignmentReport
    let songs: [Song]
}

@MainActor
extension PracticeModel {
    typealias LibraryAlignmentWorker = @Sendable (
        Song, @escaping @Sendable (Double) -> Void
    ) async throws -> (URL, AlignmentRecord)

    private enum LibraryAlignmentWork {
        case reused(Data, automaticReviewUnchanged: Bool)
        case changed
        case calibrated(URL, AlignmentRecord, LibraryCalibrationReuse.Recording?, Data?)
    }

    var canStartLibraryAlignment: Bool {
        !library.songs.isEmpty && libraryAlignmentProgress == nil && batchProgress == nil &&
            !isLoading && alignmentProgress == nil && !showAlignmentPreview && !saveProtected
    }

    var hasCompletedLibraryAlignment: Bool {
        guard let completed = completedLibraryAlignment, completed.songs.count == library.songs.count else { return false }
        return zip(completed.songs, library.songs).allSatisfy { previous, current in
            Self.sameAlignmentInputs(previous, current)
        }
    }

    func showCompletedLibraryAlignment() {
        guard libraryAlignmentProgress == nil, hasCompletedLibraryAlignment else { return }
        libraryAlignmentReport = completedLibraryAlignment?.report
    }

    func supplementalSongIDs(for report: LibraryAlignmentReport) -> Set<String> {
        eligibleLibrarySongs(in: report.failedSongIDs)
    }

    func reviewableSongIDs(for report: LibraryAlignmentReport) -> Set<String> {
        eligibleLibrarySongs(in: report.reviewSongIDs.subtracting(report.failedSongIDs))
    }

    private func eligibleLibrarySongs(in candidates: Set<String>) -> Set<String> {
        return Set(library.songs.lazy.filter { song in
            candidates.contains(song.id) && Self.skipReason(for: song) == nil
        }.map(\.id))
    }

    func supplementLibraryAlignment(_ report: LibraryAlignmentReport) {
        let ids = supplementalSongIDs(for: report)
        guard !ids.isEmpty else { return }
        startLibraryAlignment(keepSaved: false, only: ids, previousReport: report)
    }

    func reviewLibraryAlignment(_ report: LibraryAlignmentReport) {
        let ids = reviewableSongIDs(for: report)
        guard !ids.isEmpty else { return }
        startLibraryAlignment(keepSaved: false, only: ids, reviewOnly: ids, previousReport: report)
    }

    func startLibraryAlignment(keepSaved: Bool = true, only: Set<String>? = nil, reviewOnly: Set<String> = [],
                               previousReport: LibraryAlignmentReport? = nil) {
        guard canStartLibraryAlignment else { return }
        let tools = whisper
        let readySongs = library.songs.filter { (only?.contains($0.id) ?? true) && Self.skipReason(for: $0) == nil }
        if !readySongs.isEmpty {
            guard tools.hasHelper, tools.hasModel else { libraryAlignmentReport = nil; showModels = true; return }
            if readySongs.contains(where: { $0.vocalReferenceURL == nil }), AutomaticVocals.modelURL == nil {
                notice = "安装人声分离依赖后即可校准普通混音。"
                libraryAlignmentReport = nil
                showModels = true
                return
            }
        }
        let cache = storeURL.deletingLastPathComponent().appending(path: "DecodedAudio", directoryHint: .isDirectory)
        beginLibraryAlignment(only: only, reviewOnly: reviewOnly, previousReport: previousReport,
                              reuse: LibraryCalibrationReuse(tools: tools, keepSaved: keepSaved)) { saved, progress in
            var input = saved
            if !FileManager.default.isReadableFile(atPath: input.audioURL.path), let original = input.sourceAudioURL {
                guard try AudioFeatures.fingerprint(original) == input.id else { throw CocoaError(.fileReadCorruptFile) }
                input.audioURL = try await AudioImport.prepare(original, fingerprint: input.id, cache: cache)
            }
            let targets = reviewOnly.contains(input.id) ? Self.reviewIDs(input) : nil
            let record = try await LocalAnalysis.run(song: input, tools: tools, reviewing: targets) { _, value in progress(value) }
            return (input.audioURL, record)
        }
    }

    func stopLibraryAlignment() {
        libraryAlignmentProgress?.stopping = true
        libraryAlignmentJob?.cancel()
    }

    func beginLibraryAlignment(only: Set<String>? = nil, reviewOnly: Set<String> = [], previousReport: LibraryAlignmentReport? = nil,
                               reuse: LibraryCalibrationReuse? = nil, worker: @escaping LibraryAlignmentWorker) {
        guard canStartLibraryAlignment else { return }
        let ids = library.songs.map(\.id).filter { only?.contains($0) ?? true }
        guard !ids.isEmpty else { return }
        let ticket = UUID()
        libraryAlignmentID = ticket
        libraryAlignmentReport = nil
        completedLibraryAlignment = nil
        libraryAlignmentProgress = LibraryAlignmentProgress(total: ids.count)
        libraryAlignmentJob = Task { [weak self] in
            guard let self else { return }
            var report = LibraryAlignmentReport(total: ids.count)
            if only != nil { report.scope = reviewOnly.isEmpty ? .supplement : .review }
            var finishedSongIDs: Set<String> = []
            for id in ids {
                guard !Task.isCancelled else { break }
                if let song = self.library.songs.first(where: { $0.id == id }) {
                    if let reason = Self.skipReason(for: song) {
                        report.skipped += 1
                        report.details.append(.init(id: id, title: song.title, outcome: reason))
                    } else {
                        let isReview = reviewOnly.contains(id)
                        self.libraryAlignmentProgress?.songID = id
                        self.libraryAlignmentProgress?.title = song.title
                        self.libraryAlignmentProgress?.fraction = 0
                        do {
                            let result = try await self.analyzeForLibrary(song, ticket: ticket, reuse: reuse, reviewOnly: isReview,
                                                                          worker: worker)
                            try Task.checkCancellation()
                            switch result {
                            case let .reused(sidecar, automaticReviewUnchanged):
                                if sidecar != LibraryCalibrationReuse.sidecar(for: song) {
                                    self.recordChangedSong(song, outcome: .sidecarChanged, in: &report)
                                } else if let latest = self.unchangedLibrarySong(song) {
                                    report.skipped += 1
                                    report.reused += 1
                                    Self.recordReview(latest, automaticReviewUnchanged: automaticReviewUnchanged, in: &report)
                                } else {
                                    self.recordChangedSong(song, in: &report)
                                }
                            case .changed:
                                self.recordChangedSong(song, in: &report)
                            case let .calibrated(audio, alignment, recording, sidecar):
                                if reuse != nil, sidecar != LibraryCalibrationReuse.sidecar(for: song) {
                                    self.recordChangedSong(song, outcome: .sidecarChanged, in: &report)
                                } else {
                                    self.saveLibraryAlignment(audio: audio, alignment: alignment, recording: recording,
                                                              original: song, reviewOnly: isReview, report: &report)
                                }
                            }
                        } catch is CancellationError {
                            break
                        } catch {
                            guard !Task.isCancelled else { break }
                            report.failed += 1
                            report.failedSongIDs.insert(id)
                            report.details.append(.init(id: id, title: song.title, outcome: .failed(error.presentationText)))
                        }
                    }
                } else {
                    report.skipped += 1
                }
                finishedSongIDs.insert(id)
                report.finished += 1
                self.libraryAlignmentProgress?.finished = report.finished
                self.libraryAlignmentProgress?.songID = nil
                self.libraryAlignmentProgress?.fraction = 0
            }
            if let previousReport {
                report.failedSongIDs.formUnion(previousReport.failedSongIDs.subtracting(finishedSongIDs))
                report.reviewSongIDs.formUnion(previousReport.reviewSongIDs.subtracting(finishedSongIDs))
            }
            report.stopped = Task.isCancelled
            self.libraryAlignmentProgress = nil
            self.libraryAlignmentJob = nil
            if !report.stopped && report.finished == report.total {
                self.completedLibraryAlignment = LibraryAlignmentCompletion(report: report, songs: self.library.songs)
            }
            self.libraryAlignmentReport = report
        }
    }

    private func analyzeForLibrary(_ song: Song, ticket: UUID, reuse: LibraryCalibrationReuse?, reviewOnly: Bool,
                                   worker: @escaping LibraryAlignmentWorker) async throws -> LibraryAlignmentWork {
        let progress: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.libraryAlignmentID == ticket, self.libraryAlignmentProgress?.songID == song.id,
                      self.libraryAlignmentProgress?.stopping == false, value.isFinite else { return }
                let current = self.libraryAlignmentProgress?.fraction ?? 0
                self.libraryAlignmentProgress?.fraction = max(current, min(value, 1))
            }
        }
        let task = Task.detached(priority: .utility) {
            let sidecar = reuse == nil ? nil : LibraryCalibrationReuse.sidecar(for: song)
            let before = try await reuse?.recording(for: song)
            if let reuse, let before, let sidecar,
               let saved = reuse.savedCalibration(song, recording: before, sidecar: sidecar, reviewOnly: reviewOnly) {
                return LibraryAlignmentWork.reused(sidecar, automaticReviewUnchanged: saved.automaticReviewUnchanged)
            }
            let (audio, alignment) = try await worker(song, progress)
            var prepared = song
            prepared.audioURL = audio
            let after = try await reuse?.recording(for: prepared)
            if let before, before != after { return .changed }
            return .calibrated(audio, alignment, after, sidecar)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func unchangedLibrarySong(_ original: Song) -> Song? {
        guard let latest = library.songs.first(where: { $0.id == original.id }),
              Self.sameAlignmentInputs(original, latest) else { return nil }
        return latest
    }

    private static func sameAlignmentInputs(_ first: Song, _ second: Song) -> Bool {
        first.id == second.id && first.phrases == second.phrases && first.audioURL == second.audioURL &&
        first.sourceAudioURL == second.sourceAudioURL && first.language == second.language &&
        first.detectedLanguage == second.detectedLanguage && first.lyricLayoutVersion == second.lyricLayoutVersion &&
        first.vocalReferenceURL == second.vocalReferenceURL && first.duration == second.duration &&
        first.lyrics?.original == second.lyrics?.original && first.lyrics?.lines == second.lyrics?.lines &&
        (first.pendingCalibrationWrite == nil) == (second.pendingCalibrationWrite == nil) &&
        first.pendingCalibrationWrite?.previousDigest == second.pendingCalibrationWrite?.previousDigest &&
            first.calibrationReceipt == second.calibrationReceipt &&
            first.unchangedAutomaticReviewReceipt == second.unchangedAutomaticReviewReceipt
    }

    private func recordChangedSong(_ song: Song, outcome: LibraryAlignmentReport.Detail.Outcome = .changed,
                                   in report: inout LibraryAlignmentReport) {
        report.skipped += 1
        report.details.append(.init(id: song.id, title: song.title, outcome: outcome))
    }

    nonisolated static func reviewIDs(_ song: Song) -> Set<UUID> {
        let overlapping = LyricTimeline.overlappingFollowers(in: song.phrases)
        return Set(song.phrases.filter { $0.needsBoundaryReview || overlapping.contains($0.id) }.map(\.id))
    }

    private static func recordReview(_ song: Song, automaticReviewUnchanged: Bool, in report: inout LibraryAlignmentReport) {
        let review = reviewIDs(song)
        report.reviewLines += review.count
        if !automaticReviewUnchanged, song.phrases.contains(where: { $0.source != .manual && review.contains($0.id) }) {
            report.reviewSongIDs.insert(song.id)
        }
    }

    private func saveLibraryAlignment(audio: URL, alignment: AlignmentRecord,
                                      recording: LibraryCalibrationReuse.Recording?, original: Song,
                                      reviewOnly: Bool,
                                      report: inout LibraryAlignmentReport) {
        let id = original.id
        guard let latest = unchangedLibrarySong(original) else {
            recordChangedSong(original, in: &report)
            return
        }
        let wasCurrent = song?.id == id
        let previousSpan = wasCurrent ? selected?.span : nil
        let includedRows = reviewOnly ? Self.reviewIDs(latest) : nil
        var calibrated = Self.applyingAlignment(alignment, to: latest, ids: includedRows)
        calibrated.audioURL = audio
        let mixedFallback = alignment.backend.hasSuffix(" / vocal separation failed")
            || alignment.backend.hasSuffix(" / vocal model damaged")
        calibrated.calibrationReceipt = mixedFallback ? nil : recording.flatMap {
            LibraryCalibrationReuse.receipt(for: calibrated, recording: $0)
        }
        let reviewDidNotChangePhrases = reviewOnly && calibrated.phrases == latest.phrases
        if reviewDidNotChangePhrases, let receipt = calibrated.calibrationReceipt, let recording {
            calibrated.unchangedAutomaticReviewReceipt = LibraryCalibrationReuse.reviewReceipt(for: receipt, recording: recording)
        } else {
            calibrated.unchangedAutomaticReviewReceipt = nil
        }
        let status = persistCalibration(calibrated)
        if case .failed = status {
            report.failed += 1
            report.failedSongIDs.insert(id)
            report.details.append(.init(id: id, title: original.title, outcome: .failed("无法保存到曲库")))
            return
        }
        report.saved += 1
        let automaticReviewUnchanged = status == .saved && calibrated.unchangedAutomaticReviewReceipt != nil
        Self.recordReview(calibrated, automaticReviewUnchanged: automaticReviewUnchanged, in: &report)
        if case .libraryOnly = status {
            report.details.append(.init(id: id, title: original.title, outcome: .libraryOnly))
        } else if mixedFallback {
            report.details.append(.init(id: id, title: original.title, outcome: .mixedFallback))
        } else if TimedLyricCalibration.suggestsVersionMismatch(calibrated.phrases) {
            report.details.append(.init(id: id, title: original.title, outcome: .unconfirmedLyrics))
        }
        if wasCurrent { refreshAfterLibraryAlignment(previousSpan: previousSpan) }
    }

    private static func skipReason(for song: Song) -> LibraryAlignmentReport.Detail.Outcome? {
        guard !song.phrases.isEmpty else { return .noLyrics }
        guard song.phrases.contains(where: { $0.source != .manual }) else { return .manual }
        let manager = FileManager.default
        guard manager.isReadableFile(atPath: song.audioURL.path) ||
                manager.isReadableFile(atPath: song.originalAudioURL.path) else { return .noAudio }
        return nil
    }
}
