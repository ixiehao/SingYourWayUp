import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class RealLibraryTransportQATests: XCTestCase {
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    func testEachSongWhenARealLibraryIsConfigured() async {
        let environment = ProcessInfo.processInfo.environment
        guard let sourcePath = environment["SINGYOURWAYUP_QA_REAL_LIBRARY"] else {
            print("Optional real-library QA: set SINGYOURWAYUP_QA_REAL_LIBRARY to run all local tracks.")
            return
        }
        do { try await runLibrary(at: sourcePath, report: environment["SINGYOURWAYUP_QA_TRANSPORT_REPORT"]) }
        catch { XCTFail("Could not finish isolated library playback QA: \(error)") }
    }

    @MainActor
    private func runLibrary(at sourcePath: String, report: String?) async throws {
        let source = URL(fileURLWithPath: sourcePath)
        let root = FileManager.default.temporaryDirectory.appending(path: "SingYourWayUp-Transport-QA-\(UUID().uuidString)")
        let profile = root.appending(path: "Library.json")
        defer { try? FileManager.default.removeItem(at: root) }

        var library = try Library.load(from: source)
        let originals = library.songs
        XCTAssertFalse(originals.isEmpty)
        for index in library.songs.indices {
            let media = root.appending(path: "Media/\(index + 1)")
            try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
            library.songs[index].audioURL = try isolatedLink(to: originals[index].audioURL, in: media.appending(path: "Playback"))
            if let original = originals[index].sourceAudioURL {
                library.songs[index].sourceAudioURL = try isolatedLink(to: original, in: media.appending(path: "Source"))
            }
            let destination = CalibratedLRC.destination(for: library.songs[index])
            XCTAssertTrue(destination.path.hasPrefix(root.path + "/"))
        }
        library.current = nil
        try library.save(to: profile)

        let model = PracticeModel(profile: root)
        model.saveProtected = true
        defer { model.pause(); model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }
        var results = ["track\tcontainer\tduration\tpositions\twhole-song\tspeeds\tphrase\tloop\tfresh-decode\tresult"]
        var passed = 0
        for (index, original) in originals.enumerated() {
            var statuses = Array(repeating: "—", count: 6)
            let format = original.originalAudioURL.pathExtension.lowercased()
            var result = "pass"
            do {
                statuses.replaceSubrange(0..<5, with: try await exercise(original, model: model))
                var relinkPath = original.sourceAudioURL ?? original.audioURL
                if original.sourceAudioURL != nil {
                    let copyFolder = root.appending(path: "FreshInputs/\(index + 1)")
                    try FileManager.default.createDirectory(at: copyFolder, withIntermediateDirectories: true)
                    let copy = copyFolder.appending(path: relinkPath.lastPathComponent)
                    try FileManager.default.copyItem(at: relinkPath, to: copy)
                    relinkPath = copy
                }
                let decoded = try await AudioImport.prepare(relinkPath, fingerprint: original.id, cache: root.appending(path: "FreshDecodedAudio"))
                let audio = try AVAudioFile(forReading: decoded)
                let measuredDuration = Double(audio.length) / audio.processingFormat.sampleRate
                try require(abs(measuredDuration - original.duration) < 0.2, "fresh import duration disagrees with stored duration")
                statuses[5] = decoded == relinkPath ? "native" : "decoded"
                passed += 1
            } catch {
                result = String(describing: error).replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
                XCTFail("Track \(index + 1) [\(format)]: \(result)")
            }
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            results.append(([String(index + 1), format, String(format: "%.3f", original.duration)] + statuses + [result]).joined(separator: "\t"))
            if let report {
                try (results.joined(separator: "\n") + "\n").write(toFile: report, atomically: true, encoding: .utf8)
            }
        }
        XCTAssertEqual(passed, originals.count)
    }

    private func isolatedLink(to source: URL, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appending(path: source.lastPathComponent)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        return link
    }

    @MainActor
    private func exercise(_ original: Song, model: PracticeModel) async throws -> [String] {
        model.switchSong(original.id)
        await model.loadJob?.value
        model.previewJob?.cancel()
        model.cancelAlignment()
        try require(model.playable && model.song?.id == original.id, "saved audio could not be opened")
        model.setPracticeMode(false)
        model.updateSettings({ $0.speed = 1 })

        for mark in [0.10, 0.50, 0.90] {
            let target = original.duration * mark
            model.seek(target)
            try require(abs(model.position - target) < 0.01, "seek did not reach \(Int(mark * 100))% of the track")
        }
        let midpoint = original.duration * 0.50
        model.seek(midpoint)

        model.resume()
        try require(model.isPlaying, "whole-song start failed")
        try await observe(model, until: { model.position > midpoint + 0.02 }, reason: "render clock stalled after resume")
        model.pause()
        let paused = model.position
        try await Task.sleep(for: .milliseconds(45))
        model.tick()
        try require(!model.isPlaying && abs(model.position - paused) < 0.005, "pause did not hold the last position")
        model.resume()
        try await observe(model, until: { model.position > paused + 0.02 }, reason: "playback did not advance after pause/resume")

        for rate in [0.65, 1.25] {
            model.updateSettings({ $0.speed = rate })
            let before = model.position
            try await observe(model, until: { model.position > before + 0.02 }, reason: "render clock stalled at \(rate)×")
            try require(model.isPlaying && model.audio.speed == rate, "failed to apply \(rate)× speed")
        }
        model.pause()

        let phraseStatus: String
        if let song = model.song, let candidate = song.phrases.enumerated().first(where: { index, phrase in
            guard phrase.span != nil,
                  let range = song.settings.playbackSpan(in: song.phrases, at: index, duration: song.duration) else { return false }
            return range.start < original.duration - 0.15 && range.duration > 0.18
        }) {
            model.setPracticeMode(true)
            model.updateSettings({ $0.loop = false })
            model.select(candidate.element.id)
            try require(model.isPlaying && model.selected?.id == candidate.element.id, "selected lyric did not start practice playback")
            let practiceStart = model.position
            try await observe(model, until: { model.position > practiceStart + 0.02 }, reason: "practice line did not render")
            model.pause()
            phraseStatus = "selected"
        } else {
            phraseStatus = "no-timed-line"
        }

        let sample = Span(midpoint, midpoint + 0.14)
        try model.audio.play(sample, repeats: 2, gap: 0.08)
        model.tick()
        try await observe(model, until: { model.isWaiting }, reason: "finite loop never reached its repeat gap")
        try require(abs(model.position - sample.end) < 0.03, "repeat gap did not hold the end boundary")
        try await observe(model, until: { model.isPlaying && !model.isWaiting && model.position < sample.end - 0.01 }, reason: "finite loop did not restart from its start boundary")
        try await observe(model, until: { !model.isPlaying }, reason: "finite loop did not stop after its requested repeats")
        try require(abs(model.position - sample.end) < 0.03, "completed loop did not hold the end boundary")
        try model.audio.play(sample, repeats: 0)
        model.tick()
        try await observe(model, until: { model.position > sample.start + 0.02 }, reason: "continuous buffered loop did not render")
        model.pause()
        try require(!model.isPlaying, "continuous loop could not be stopped")
        return ["10/50/90%", "play/pause/resume", "0.65/1/1.25", phraseStatus, "finite+gap/continuous"]
    }

    @MainActor
    private func observe(_ model: PracticeModel, until predicate: () -> Bool, reason: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        repeat {
            model.tick()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        throw Failure(reason)
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
