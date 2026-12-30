import AppKit
import Foundation
import UniformTypeIdentifiers
import SingYourWayUpCore

@MainActor
extension PracticeModel {
    var whisper: WhisperTools { WhisperTools.discover(in: storeURL.deletingLastPathComponent()) }

    func startAlignmentIfNeeded() {
        guard libraryAlignmentProgress == nil, let song, !phrases.isEmpty, song.analysis == nil,
              song.lyrics?.isCalibratedLRC != true, analysisJob == nil else { return }
        let hasTiming = phrases.contains { $0.span != nil }
        let needsCalibration = song.lyrics?.format == "lrc" && phrases.filter { $0.translation != nil }.count >= 2
        guard !hasTiming || needsCalibration else { return }
        if !needsPracticeModels { startAlignment(applyWhenReady: true) }
    }

    func startAlignment(applyWhenReady: Bool = true) {
        guard libraryAlignmentProgress == nil, let song, !song.phrases.isEmpty, !missingAudio, !isLoading else { return }
        guard whisper.hasHelper else { showModels = true; return }
        guard whisper.hasModel else { showModels = true; return }
        guard song.vocalReferenceURL != nil || AutomaticVocals.modelURL != nil else {
            notice = "安装人声分离依赖后即可校准普通混音。"
            showModels = true
            return
        }
        cancelAlignment(keepingPreparedOpening: true)
        let ticket = analysisID
        let tools = whisper
        let needsPreview = song.phrases.contains { $0.span != nil }
        alignmentProgress = 0
        alignmentStage = "准备本机分析"
        notice = nil
        analysisJob = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                try await LocalAnalysis.run(song: song, tools: tools, opening: { [weak self] phrase in
                    Task { @MainActor in
                        guard let self, self.analysisID == ticket, self.alignmentProgress != nil,
                              self.practiceOpening == nil, self.phrases.first?.id == phrase.id,
                              self.phrases.first?.text == phrase.text else { return }
                        self.practiceOpening = phrase
                    }
                }) { [weak self] stage, progress in
                    Task { @MainActor in
                        guard let self, self.analysisID == ticket, let previous = self.alignmentProgress,
                              progress >= previous else { return }
                        self.alignmentStage = stage
                        self.alignmentProgress = progress
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.analysisID == ticket, self.song?.id == song.id, !Task.isCancelled else { return }
                let revisionChanged = self.phrases.map(\.id) != song.phrases.map(\.id) ||
                    self.phrases.contains { $0.source == .manual }
                if !applyWhenReady && (needsPreview || revisionChanged) {
                    self.alignmentPreview = result
                    self.showAlignmentPreview = true
                } else {
                    self.alignmentPreview = result
                    self.applyAlignment(ids: nil)
                }
            } catch is CancellationError {
            } catch {
                guard let self, self.analysisID == ticket, !Task.isCancelled else { return }
                self.notice = error.presentationText
            }
            guard let self, self.analysisID == ticket else { return }
            self.alignmentProgress = nil
            self.clearPreparedOpening(continuingWithAlignedPhrase: true)
            self.analysisJob = nil
        }
    }

    func chooseVocalReference() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        let locale = InterfaceLanguage.currentLocale
        panel.title = LocalizedStringResource("选择人声参考").inLocale(locale)
        panel.prompt = LocalizedStringResource("打开").inLocale(locale)
        panel.message = LocalizedStringResource("请选择与当前歌曲同一时间轴的人声文件。播放仍使用原歌曲。").inLocale(locale)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        change { $0.vocalReferenceURL = url }
        startAlignment()
    }

    func clearVocalReference() {
        cancelAlignment()
        change { $0.vocalReferenceURL = nil }
    }

    func cancelAlignment(keepingPreparedOpening: Bool = false) {
        analysisID = UUID()
        analysisJob?.cancel()
        analysisJob = nil
        openingPreparationJob?.cancel()
        openingPreparationJob = nil
        alignmentProgress = nil
        if !keepingPreparedOpening { clearPreparedOpening() }
        alignmentPreview = nil
        showAlignmentPreview = false
    }

    func applyAlignment(ids: Set<UUID>?) {
        guard libraryAlignmentProgress == nil, let record = alignmentPreview, let song else { return }
        let priorSpan = selected?.span
        let calibrated = Self.applyingAlignment(record, to: song, ids: ids)
        guard saveCalibration(calibrated) else {
            showAlignmentPreview = true
            return
        }
        refreshAfterAlignment(previousSpan: priorSpan)
        let uncertain = phrases.filter { $0.source == .uncertain }.count
        let missing = phrases.filter { $0.span == nil }.count
        let unconfirmed = TimedLyricCalibration.suggestsVersionMismatch(phrases)
        let extra = record.unmatchedAudio?.count ?? 0
        if record.backend.hasSuffix(" / vocal separation failed") {
            notice = "已保存原曲校准结果。\(uncertain) 句待校准，人声分离未完成。"
        } else if record.backend.hasSuffix(" / vocal model damaged") {
            notice = "已保存原曲校准结果。\(uncertain) 句待校准，人声模型校验失败，请重新安装。"
        } else if missing * 2 >= phrases.count {
            notice = "已保存校准结果。\(uncertain) 句待校准，请核对音频版本和歌曲语言。"
        } else if unconfirmed {
            notice = "已保存校准结果。\(uncertain) 句待校准，录音中未确认到歌词，请核对音频与歌词版本。"
        } else if extra > 0 {
            notice = "已保存校准结果。\(uncertain) 句待校准，\(extra) 段可能有未匹配的人声。"
        } else {
            notice = uncertain == 0 ? "已保存校准结果。" : "已保存校准结果。\(uncertain) 句待校准。"
        }
        showAlignmentPreview = false
        alignmentPreview = nil
    }

    static func applyingAlignment(_ record: AlignmentRecord, to song: Song, ids: Set<UUID>? = nil) -> Song {
        var calibrated = song
        let updates = Dictionary(uniqueKeysWithValues: record.phrases.map { ($0.id, $0) })
        calibrated.analysis = record
        var selectedRows = Set<Int>()
        for index in calibrated.phrases.indices {
            let existing = calibrated.phrases[index]
            guard existing.source != .manual, ids?.contains(existing.id) ?? true,
                  var updated = updates[existing.id], updated.text == existing.text else { continue }
            updated.translation = existing.translation
            updated.language = existing.language
            if updated.span == nil, existing.span != nil {
                updated.span = existing.span
                updated.issue = TimedLyricCalibration.retainedTimingIssue
            }
            calibrated.phrases[index] = updated
            if ids != nil { selectedRows.insert(index) }
        }
        if ids != nil {
            fitSelectedRows(&calibrated.phrases, selected: selectedRows, original: song.phrases, duration: song.duration)
        } else {
            let imported = calibrated.lyrics.map { LyricImport.phrases(from: $0, duration: calibrated.duration) } ?? []
            let ordered = TimedLyricCalibration.restoreReversedTimedRows(calibrated.phrases, imported: imported,
                                                                         duration: calibrated.duration)
            var protected = ordered
            let restored = restoreCollapsedStarts(in: &protected, previous: song.phrases, duration: song.duration)
            calibrated.phrases = TimedLyricCalibration.clipAutomaticOverlaps(protected)
            if !restored.isEmpty {
                calibrated.analysis?.phrases = record.phrases.map { row in
                    guard let span = restored[row.id] else { return row }
                    var revised = row
                    retainPreviousTiming(&revised, span: span)
                    return revised
                }
            }
        }
        return calibrated
    }

    private static func restoreCollapsedStarts(in rows: inout [Phrase], previous: [Phrase], duration: Double) -> [UUID: Span] {
        let timed = rows.indices.filter { rows[$0].span != nil }
        var restored: [UUID: Span] = [:]
        for (position, index) in timed.enumerated().dropLast() {
            let following = timed[position + 1]
            guard let first = rows[index].span, let second = rows[following].span,
                  rows[index].source != .manual, rows[following].source != .manual,
                  rows[index].source == .uncertain || rows[following].source == .uncertain,
                  (first.start >= second.start || abs(first.start - second.start) <= 0.25),
                  first.end - second.start >= 0.75,
                  let oldFirst = previous[index].span?.bounded(by: duration),
                  let oldSecond = previous[following].span?.bounded(by: duration), oldFirst.end <= oldSecond.start else { continue }

            // A repeated lyric can be matched to the previous occurrence, even
            // reversing the two starts. Use the
            // last non-overlapping timings if they fit alongside the surrounding lines.
            if position > 0, let neighbor = rows[timed[position - 1]].span, neighbor.end > oldFirst.start { continue }
            if position + 2 < timed.count {
                let neighborIndex = timed[position + 2]
                if let neighbor = rows[neighborIndex].span, neighbor.start < oldSecond.end {
                    guard rows[neighborIndex].source != .manual,
                          abs(neighbor.start - oldSecond.start) <= 0.25,
                          let oldNeighbor = previous[neighborIndex].span?.bounded(by: duration),
                          oldNeighbor.start >= oldSecond.end else { continue }
                }
            }
            retainPreviousTiming(&rows[index], span: oldFirst)
            retainPreviousTiming(&rows[following], span: oldSecond)
            restored[rows[index].id] = oldFirst
            restored[rows[following].id] = oldSecond
        }
        return restored
    }

    private static func retainPreviousTiming(_ row: inout Phrase, span: Span) {
        row.span = span
        row.source = .uncertain
        row.confidence = nil
        row.issue = TimedLyricCalibration.retainedTimingIssue
    }

    private static func fitSelectedRows(_ rows: inout [Phrase], selected: Set<Int>, original: [Phrase], duration: Double) {
        guard !selected.isEmpty else { return }
        let fixedRows = rows.indices.filter { !selected.contains($0) && rows[$0].span != nil }
        var first = 0
        var previousEnd = 0.0
        for boundary in fixedRows + [rows.count] {
            let fixed = boundary < rows.count ? rows[boundary].span : nil
            let limit = fixed?.start ?? duration
            let group = first..<boundary
            var end = previousEnd
            var canKeepGroup = true
            for index in group where selected.contains(index) {
                guard let proposed = rows[index].span else { continue }
                let fitted = Span(max(end, proposed.start), min(limit, proposed.end))
                if fitted != proposed {
                    let replacement = fitted.duration >= 0.16 ? fitted : original[index].span
                    if let replacement, replacement.start < end || replacement.end > limit {
                        canKeepGroup = false
                        break
                    }
                    markTimingConflict(&rows[index], keeping: replacement)
                }
                if let span = rows[index].span { end = span.end }
            }
            // A fallback must not collide with an earlier line that was updated in this same group.
            if !canKeepGroup {
                for index in group where selected.contains(index) {
                    markTimingConflict(&rows[index], keeping: original[index].span)
                }
            }
            if let fixed { previousEnd = fixed.end }
            first = boundary + 1
        }
    }

    private static func markTimingConflict(_ row: inout Phrase, keeping span: Span?) {
        row.span = span
        row.source = .uncertain
        row.confidence = nil
        row.issue = TimedLyricCalibration.overlapIssue
    }

    func refreshAfterAlignment(previousSpan: Span?) {
        if previousSpan == nil, !isPlaying, editingPhraseID == nil, let span = selected?.span, position == 0 {
            seek(span.start)
        } else if shouldReschedulePhrase && previousSpan != selected?.span {
            resume()
        }
    }

    private enum Component: Equatable, Sendable {
        case core, speech, vocals, dictionary

        var title: LocalizedStringResource {
            switch self {
            case .core: return "安装基础组件"
            case .speech: return "安装语音识别模型"
            case .vocals: return "安装人声分离模型"
            case .dictionary: return "安装日语词典"
            }
        }

        var weight: Double {
            switch self {
            case .core: return 10
            case .speech: return 190
            case .vocals: return 39
            case .dictionary: return 9
            }
        }

        func install(in profile: URL, progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
            switch self {
            case .core: try await CoreDependencyDownload.install(in: profile, progress: progress)
            case .speech: try await WhisperTools.discover(in: profile).install(progress: progress)
            case .vocals: try await VocalModelDownload.install(in: profile, progress: progress)
            case .dictionary: try await CoreDependencyDownload.installDictionary(in: profile, progress: progress)
            }
        }
    }

    func preparePhrasePractice() {
        guard playable, let song, !song.phrases.isEmpty, alignmentProgress == nil,
              libraryAlignmentProgress == nil, downloadJob == nil else { return }
        var missing: [Component] = []
        if !whisper.hasHelper { missing.append(.core) }
        if !whisper.hasModel { missing.append(.speech) }
        if song.vocalReferenceURL == nil && AutomaticVocals.modelURL == nil { missing.append(.vocals) }
        if missing.isEmpty { startAlignment() }
        else { install(missing, thenAlign: song.id) }
    }

    var needsPracticeModels: Bool {
        !whisper.hasHelper || !whisper.hasModel || (song?.vocalReferenceURL == nil && AutomaticVocals.modelURL == nil)
    }

    func downloadModel() { install([.speech]) }

    func downloadDependencies(vocal: Bool) { install([vocal ? .vocals : .core]) }

    func downloadJapaneseDictionary() { install([.dictionary]) }

    private func prepareOpeningWhileDownloading(for id: String?, ticket: UUID) {
        guard let id, preparationSongID == id, let song, song.id == id, practiceOpening == nil,
              openingPreparationJob == nil, analysisJob == nil, downloadFractions.contains(where: { $0 < 1 }),
              !downloadFractions.isEmpty, whisper.hasHelper, whisper.hasModel else { return }
        let tools = whisper
        openingPreparationJob = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try await LocalAnalysis.prepareOpeningOnMix(song, tools: tools) }
            let result = try? await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, self.downloadID == ticket, self.song?.id == id,
                  let result, self.phrases.first?.id == result.id, self.phrases.first?.text == result.text else { return }
            self.practiceOpening = result
        }
    }

    private func install(_ components: [Component], thenAlign songID: String? = nil) {
        guard downloadJob == nil, let first = components.first else { return }
        let ticket = UUID()
        downloadID = ticket
        preparationSongID = songID
        downloadError = nil
        downloadProgress = 0
        downloadFractions = components.map { _ in 0 }
        downloadStage = first.title
        let weights = components.map(\.weight)
        let total = weights.reduce(0, +)
        let profile = storeURL.deletingLastPathComponent()
        prepareOpeningWhileDownloading(for: songID, ticket: ticket)
        downloadJob = Task { [weak self] in
            let worker = Task.detached(priority: .utility) {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (index, component) in components.enumerated() {
                        group.addTask {
                            try Task.checkCancellation()
                            try await component.install(in: profile) { detail, fraction in
                                Task { @MainActor in
                                    guard let self, self.downloadID == ticket, self.downloadProgress != nil else { return }
                                    self.downloadFractions[index] = max(self.downloadFractions[index], min(0.99, fraction))
                                    if components.count == 1 { self.downloadStage = detail }
                                    self.downloadProgress = zip(self.downloadFractions, weights).reduce(0) { $0 + $1.0 * $1.1 } / total
                                }
                            }
                            await MainActor.run { [weak self] in
                                guard let self, self.downloadID == ticket else { return }
                                self.downloadFractions[index] = 1
                                if components.count > 1, let pending = self.downloadFractions.firstIndex(where: { $0 < 1 }) {
                                    self.downloadStage = components[pending].title
                                }
                                self.downloadProgress = zip(self.downloadFractions, weights).reduce(0) { $0 + $1.0 * $1.1 } / total
                                if component == .core || component == .dictionary {
                                    JapaneseReading.refreshDictionary()
                                    self.dictionaryRevision = UUID()
                                }
                                self.prepareOpeningWhileDownloading(for: songID, ticket: ticket)
                            }
                        }
                    }
                    for try await _ in group {}
                }
            }
            do {
                try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.downloadID == ticket else { return }
                self.downloadProgress = nil
                self.downloadJob = nil
                self.preparationSongID = nil
                if let songID {
                    if self.song?.id == songID { self.startAlignment() }
                } else if components != [.dictionary] {
                    self.notice = "本机依赖已安装并校验。"
                    self.startAlignmentIfNeeded()
                }
            } catch {
                guard let self, self.downloadID == ticket else { return }
                self.downloadProgress = nil
                self.downloadJob = nil
                if !(error is CancellationError) { self.downloadError = error.presentationText }
            }
        }
    }

    func cancelDownload() {
        downloadID = UUID()
        downloadJob?.cancel()
        downloadJob = nil
        if preparationSongID != nil {
            openingPreparationJob?.cancel()
            openingPreparationJob = nil
            clearPreparedOpening()
        }
        downloadProgress = nil
        preparationSongID = nil
    }

    func restoreImportedTimes() {
        guard batchProgress == nil, let song, let lyrics = song.lyrics else { return }
        let reset = LyricImport.phrases(from: lyrics, duration: song.duration, levels: levels)
        let importedBySource = Dictionary(grouping: reset, by: \.sourceIDs)
        let currentBySource = Dictionary(grouping: song.phrases, by: \.sourceIDs)
        var revised = song.phrases
        for index in revised.indices {
            let row = revised[index]
            guard row.source != .manual || row.timingShiftedAsGroup == true,
                  let imported = importedBySource[row.sourceIDs] else { continue }
            // A direct text edit keeps its imported timing when the source still identifies one row.
            let match = imported.first { $0.text == row.text } ??
                (imported.count == 1 && currentBySource[row.sourceIDs]?.count == 1 ? imported.first : nil)
            guard let match else { continue }
            revised[index].span = match.span
            revised[index].source = match.source
            revised[index].issue = match.issue
            revised[index].confidence = nil
            revised[index].timingShiftedAsGroup = nil
        }
        guard revised != song.phrases else { return }
        cancelAlignment()
        pause()
        rememberEdits()
        change(syncLyrics: true) { $0.phrases = revised }
    }

    func anchorFirstLyricAtPlayhead() {
        guard let song, let lyrics = song.lyrics,
              let first = song.phrases.first, editingPhraseID == first.id else { return }
        let imported = LyricImport.phrases(from: lyrics, duration: song.duration)
        let onset = position
        guard var rows = TimedLyricCalibration.anchoringFirst(song.phrases, imported: imported,
                                                              onset: onset, duration: song.duration) else {
            notice = "首句起点与现有句界冲突，请把播放位置放在首句实际开唱处。"
            return
        }
        cancelAlignment()
        pause()
        rememberEdits()
        rows[0].timingShiftedAsGroup = nil
        change(syncLyrics: true) { $0.phrases = rows }
        seek(onset)
        notice = "已设定首句起点，按首句估算的句子仍可逐句复核。"
    }

    var canAnchorFirstLyric: Bool {
        guard let song, let first = song.phrases.first, first.id == editingPhraseID,
              let primary = first.sourceIDs.first else { return false }
        return song.lyrics?.lines.contains { $0.id == primary && $0.start != nil } == true
    }

    func offsetTimes(by offset: Double) {
        guard batchProgress == nil, offset.isFinite, offset != 0, let duration = song?.duration else { return }
        cancelAlignment()
        pause()
        rememberEdits()
        change(syncLyrics: true) {
            for index in $0.phrases.indices {
                guard let old = $0.phrases[index].span else { continue }
                var row = $0.phrases[index]
                let individuallyEdited = row.source == .manual && row.timingShiftedAsGroup != true
                row.span = Span(old.start + offset, old.end + offset).bounded(by: duration)
                row.source = row.span == nil && !individuallyEdited ? .uncertain : .manual
                row.issue = row.span == nil ? "偏移后时间超界" : nil
                row.confidence = nil
                row.timingShiftedAsGroup = individuallyEdited ? nil : true
                $0.phrases[index] = row
            }
        }
    }

    func restoreAutomaticForSelected() {
        guard let selected, let auto = song?.analysis?.phrases.first(where: { $0.id == selected.id && $0.text == selected.text }) else { return }
        pause()
        rememberEdits()
        change(syncLyrics: true) {
            guard let index = $0.phrases.firstIndex(where: { $0.id == auto.id }) else { return }
            $0.phrases[index].span = auto.span
            $0.phrases[index].source = auto.source
            $0.phrases[index].confidence = auto.confidence
            $0.phrases[index].issue = auto.issue
            $0.phrases[index].timingShiftedAsGroup = nil
        }
    }

    @discardableResult
    func splitPhrase(_ original: Phrase, at cuts: [Int], playhead: Double) -> Bool {
        guard batchProgress == nil, let index = phrases.firstIndex(where: { $0.id == original.id }),
              phrases[index] == original, !cuts.isEmpty,
              let segments = LyricDivision(original.text).segments(at: cuts),
              let spans = LyricDivision.spans(for: segments, within: original.span, playhead: playhead)
        else { return false }
        cancelAlignment()
        pause()
        rememberEdits()
        let split = zip(segments, spans).enumerated().map { offset, segment in
            let (text, span) = segment
            var row = Phrase(sourceIDs: original.sourceIDs, text: text, span: span, source: span == nil ? .uncertain : .manual)
            row.language = original.language
            if offset == 0 {
                row.id = original.id
                row.translation = original.translation
            }
            return row
        }
        change(syncLyrics: true) {
            $0.phrases.replaceSubrange(index...index, with: split)
            $0.selected = original.id
        }
        editPhrase(original.id, editText: false, preservePosition: true)
        return true
    }

    @discardableResult
    func mergeWithNext(_ selected: Phrase, next: Phrase) -> Bool {
        guard batchProgress == nil, let index = phrases.firstIndex(where: { $0.id == selected.id }),
              index + 1 < phrases.count, phrases[index] == selected, phrases[index + 1] == next else { return false }
        let span: Span?
        let hasCompleteTiming = selected.span != nil && next.span != nil
        if let a = selected.span, let b = next.span { span = Span(min(a.start, b.start), max(a.end, b.end)) }
        else { span = selected.span ?? next.span }
        cancelAlignment()
        pause()
        rememberEdits(kind: .merge)
        var merged = Phrase(sourceIDs: selected.sourceIDs + next.sourceIDs.filter { !selected.sourceIDs.contains($0) },
                            text: selected.text + "\n" + next.text,
                            span: span, source: hasCompleteTiming ? .manual : .uncertain,
                            issue: !hasCompleteTiming && span != nil ? TimedLyricCalibration.retainedTimingIssue : nil)
        merged.id = selected.id
        merged.language = selected.language == next.language ? selected.language : .mixed
        let translations = [selected.translation, next.translation].compactMap { $0 }
        merged.translation = translations.isEmpty ? nil : translations.joined(separator: "\n")
        change(syncLyrics: true) {
            $0.phrases.replaceSubrange(index...(index + 1), with: [merged])
            $0.selected = selected.id
        }
        editPhrase(selected.id, editText: false, preservePosition: true)
        return true
    }

    func addSourceLine(_ text: String, number: Int) {
        guard let song, var lyrics = song.lyrics, !text.trimmingCharacters(in: .whitespaces).isEmpty,
              !lyrics.lines.contains(where: { row in row.number == number && row.text == text && phrases.contains(where: { $0.sourceIDs.contains(row.id) }) })
        else { return }
        cancelAlignment()
        rememberEdits()
        let line = lyrics.lines.first(where: { $0.number == number && $0.text == text })
            ?? SourceLine(number: number, paragraph: 0, text: text)
        let following = lyrics.lines.first { $0.number > number }?.id
        let insertion = phrases.firstIndex { following.map($0.sourceIDs.contains) ?? false } ?? phrases.count
        let row = Phrase(sourceIDs: [line.id], text: text, span: nil, source: .uncertain, issue: "待自动对齐")
        if !lyrics.lines.contains(where: { $0.id == line.id }) {
            lyrics.lines.insert(line, at: lyrics.lines.firstIndex(where: { $0.number > number }) ?? lyrics.lines.count)
        }
        change(syncLyrics: true) {
            $0.lyrics = lyrics
            $0.phrases.insert(row, at: insertion)
            $0.selected = row.id
        }
    }
}
