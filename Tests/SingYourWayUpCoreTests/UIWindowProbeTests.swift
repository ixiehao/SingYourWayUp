import AppKit
import SingYourWayUpCore
import SwiftUI
import XCTest
@testable import SingYourWayUp

/// Opt-in design check: hosts the real practice window offscreen in a borderless
/// window and snapshots its view hierarchy, so layout can be reviewed without
/// screen-recording permission.
///
///     SINGYOURWAYUP_UI_PROBE=1 swift test --filter UIWindowProbeTests
///
/// PNGs land in `SINGYOURWAYUP_UI_PROBE_DIR` (default `/tmp/singyourwayup-design`).
/// Skipped in normal runs because it launches a window and takes seconds.
@MainActor
final class UIWindowProbeTests: XCTestCase {
    func testRenderPracticeWindow() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE"] == "1",
                          "Set SINGYOURWAYUP_UI_PROBE=1 to render the offscreen design snapshots.")
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources", directoryHint: .isDirectory)
        // The bundle the tests run from has no Tabler resources; point the icon
        // lookup at the source tree so the snapshot matches the shipped app.
        setenv("SINGYOURWAYUP_TABLER_DIR", resources.appending(path: "Tabler").path, 1)

        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE_DIR"]
                         ?? "/tmp/singyourwayup-design", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-UIProbe-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // Isolated preferences so the host's saved toggles never leak in, and
        // opt in to pass tracking: these snapshots cover the enabled state.
        let model = PracticeModel(profile: folder,
                                  preferences: UserDefaults(suiteName: "SingYourWayUp-UIProbe-\(UUID().uuidString)")!)
        model.setTracksPass(true)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            model.insightJob?.cancel()
            model.stopGuideTone()
            model.audio.unload()
        }
        model.openDemo(title: "Demo", assets: resources.appending(path: "PracticeDemo", directoryHint: .isDirectory))
        await model.loadJob?.value
        await model.previewJob?.value
        guard let first = model.phrases.first else {
            XCTFail("demo did not load phrases")
            return
        }
        // Give the snapshot one line in each practice state so the list chips,
        // the 10-segment footer and the console identity pill all have content:
        // line 1 passed, line 2 in practice + marked hard, line 3 needs review.
        let ids = model.phrases.map(\.id)
        model.cyclePracticeState(for: ids[0])
        model.cyclePracticeState(for: ids[0])
        model.cyclePracticeState(for: ids[1])
        model.toggleHardMark(for: ids[1])
        model.change { song in
            guard let index = song.phrases.firstIndex(where: { $0.id == ids[2] }) else { return }
            song.phrases[index].source = .uncertain
        }
        model.select(ids[1], play: false)
        model.pause()
        await Task.yield()

        // 880 is the minimum window width; 1060 is the default size.
        let sizes: [(String, CGFloat, CGFloat)] = [("v3-practice-1060", 1060, 760), ("v3-practice-880", 880, 590)]
        for (label, width, height) in sizes {
            for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let view = PracticeView(model: model)
                    .frame(width: width, height: height)
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "zh-Hans"))
                let png = try XCTUnwrap(snapshot(view, size: NSSize(width: width, height: height)),
                                        "snapshot failed for \(label)-\(mode)")
                try png.write(to: output.appending(path: "\(label)-\(mode).png"))
            }
        }

        // Calibration is a full workspace in v3: line table on the left, the
        // stretched waveform card on the right.
        model.setViewMode(.calibrate)
        if let span = model.phrases[1].span {
            model.seekForCalibration(span.start + span.duration * 0.4, phraseID: ids[1])
        }
        model.pause()
        await Task.yield()
        let calibrationSizes: [(String, CGFloat, CGFloat)] = [("v3-calibrate-1060", 1060, 760), ("v3-calibrate-880", 880, 590)]
        for (label, width, height) in calibrationSizes {
            for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let view = PracticeView(model: model)
                    .frame(width: width, height: height)
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "zh-Hans"))
                let png = try XCTUnwrap(snapshot(view, size: NSSize(width: width, height: height)),
                                        "snapshot failed for \(label)-\(mode)")
                try png.write(to: output.appending(path: "\(label)-\(mode).png"))
            }
        }
        model.setViewMode(.practice)

        // A regular imported song exposes pronunciation; the built-in demo
        // intentionally does not. Exercise the real-song sidebar separately.
        let audio = folder.appending(path: "Own.wav")
        let lyrics = folder.appending(path: "Own.srt")
        try FileManager.default.copyItem(at: resources.appending(path: "PracticeDemo/Demo.wav"), to: audio)
        try FileManager.default.copyItem(at: resources.appending(path: "PracticeDemo/Demo.srt"), to: lyrics)
        model.ingest([audio, lyrics])
        await model.loadJob?.value
        model.pause()
        XCTAssertFalse(model.isPracticeDemo)
        XCTAssertNotNil(model.selected)
        await Task.yield()
        for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let view = PracticeView(model: model)
                .frame(width: 880, height: 590)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "zh-Hans"))
            let png = try XCTUnwrap(snapshot(view, size: NSSize(width: 880, height: 590)))
            try png.write(to: output.appending(path: "own-song-880-\(mode).png"))
        }
    }

    /// The boundary-calibration block on its own, in the 300 pt panel column:
    /// default, precise form open and lyric-editing states. Same opt-in env.
    func testRenderCalibrationBlock() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE"] == "1",
                          "Set SINGYOURWAYUP_UI_PROBE=1 to render the offscreen design snapshots.")
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources", directoryHint: .isDirectory)
        setenv("SINGYOURWAYUP_TABLER_DIR", resources.appending(path: "Tabler").path, 1)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE_DIR"]
                         ?? "/tmp/singyourwayup-design", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-CalibProbe-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = PracticeModel(profile: folder,
                                  preferences: UserDefaults(suiteName: "SingYourWayUp-CalibProbe-\(UUID().uuidString)")!)
        model.setTracksPass(true)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            model.insightJob?.cancel()
            model.stopGuideTone()
            model.audio.unload()
        }
        model.openDemo(title: "Demo", assets: resources.appending(path: "PracticeDemo", directoryHint: .isDirectory))
        await model.loadJob?.value
        await model.previewJob?.value
        guard let first = model.phrases.first else {
            XCTFail("demo did not load phrases")
            return
        }
        model.select(first.id)
        model.pause()
        // Park the playhead inside the first phrase so the blue line, not just
        // the clamped handle at x=0, is visible in the snapshots.
        model.seekForCalibration(0.95, phraseID: first.id)
        await Task.yield()

        func accent(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 1.0, green: 0.44, blue: 0.48) : Color(red: 0.87, green: 0.16, blue: 0.24)
        }
        func playhead(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 0.50, green: 0.78, blue: 1.0) : Color(red: 0.12, green: 0.32, blue: 0.67)
        }
        func surface(_ scheme: ColorScheme) -> Color {
            scheme == .dark ? Color(red: 0.125, green: 0.141, blue: 0.196) : .white
        }
        let column: (Bool, ColorScheme, Double) -> AnyView = { precise, scheme, height in
            AnyView(CalibrationView(model: model, phrase: first, accent: accent(scheme), playheadColor: playhead(scheme),
                                    showsRomanization: false, editStructure: { _ in }, opensPrecise: precise)
                .padding(PracticePanel.inset)
                .frame(width: PracticePanel.width, height: height, alignment: .topLeading)
                .background(surface(scheme))
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "zh-Hans")))
        }

        for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            for (variant, precise, height) in [("calib-300", false, 190.0), ("calib-300-exact", true, 330.0)] {
                let png = try XCTUnwrap(snapshot(column(precise, scheme, height),
                                                 size: NSSize(width: PracticePanel.width, height: height)),
                                        "snapshot failed for \(variant)-\(mode)")
                try png.write(to: output.appending(path: "\(variant)-\(mode).png"))
            }
        }
        model.editPhrase(first.id)
        await Task.yield()
        let editing = try XCTUnwrap(snapshot(column(false, .light, 280),
                                             size: NSSize(width: PracticePanel.width, height: 280)),
                                    "snapshot failed for calib-300-edit-light")
        try editing.write(to: output.appending(path: "calib-300-edit-light.png"))
    }

    /// The idle insight card ("音域") in the 272 pt console column: suggestion
    /// offered, suggestion applied, and the state before any pitch feedback
    /// (no comfortable top yet). Same opt-in env as the window probe.
    func testRenderVocalRangeCard() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE"] == "1",
                          "Set SINGYOURWAYUP_UI_PROBE=1 to render the offscreen design snapshots.")
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE_DIR"]
                         ?? "/tmp/singyourwayup-design", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let range = PhraseVocalRange(lowFrequency: 220, highFrequency: 329.63, lowNote: "A3", highNote: "E4",
                                     spanSemitones: 7, frameCount: 120)
        let width = PracticePanel.contentWidth
        for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let accent = scheme == .dark
                ? Color(red: 1.0, green: 0.44, blue: 0.48)
                : Color(red: 0.87, green: 0.16, blue: 0.24)
            let review = scheme == .dark
                ? Color(red: 0.89, green: 0.72, blue: 0.47)
                : Color(red: 0.48, green: 0.30, blue: 0.10)
            let surface = scheme == .dark
                ? Color(red: 0.125, green: 0.141, blue: 0.196)
                : .white
            let variants: [(String, Double?, Int?, Bool)] = [
                ("range-card-offer", 293.66, -2, false),
                ("range-card-applied", 293.66, -2, true),
                ("range-card-nofeedback", nil, nil, false),
            ]
            for (label, comfortable, suggestion, applied) in variants {
                let card = VocalRangeCard(range: range, comfortableHigh: comfortable, suggestion: suggestion,
                                          applied: applied, accent: accent, review: review, onApply: { _ in })
                    .padding(PracticePanel.inset)
                    .frame(width: width, height: 160, alignment: .topLeading)
                    .background(surface)
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, Locale(identifier: "zh-Hans"))
                let png = try XCTUnwrap(snapshot(card, size: NSSize(width: width, height: 160)),
                                        "snapshot failed for \(label)-\(mode)")
                try png.write(to: output.appending(path: "\(label)-\(mode).png"))
            }
        }
    }

    /// "学习过关" is opt-in (Settings › 练唱), off by default. These snapshots
    /// cover the default state of the practice / calibration windows and both
    /// positions of the new Settings row. Same opt-in env as the window probe.
    func testRenderPassTrackingOffAndSettings() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE"] == "1",
                          "Set SINGYOURWAYUP_UI_PROBE=1 to render the offscreen design snapshots.")
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources", directoryHint: .isDirectory)
        setenv("SINGYOURWAYUP_TABLER_DIR", resources.appending(path: "Tabler").path, 1)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SINGYOURWAYUP_UI_PROBE_DIR"]
                         ?? "/tmp/singyourwayup-design", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-PassOptProbe-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let model = PracticeModel(profile: folder,
                                  preferences: UserDefaults(suiteName: "SingYourWayUp-PassOptProbe-\(UUID().uuidString)")!)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            model.insightJob?.cancel()
            model.stopGuideTone()
            model.audio.unload()
        }
        XCTAssertFalse(model.tracksPass, "pass tracking must default to off")
        model.openDemo(title: "Demo", assets: resources.appending(path: "PracticeDemo", directoryHint: .isDirectory))
        await model.loadJob?.value
        await model.previewJob?.value
        guard let first = model.phrases.first else {
            XCTFail("demo did not load phrases")
            return
        }
        model.select(model.phrases.count > 1 ? model.phrases[1].id : first.id, play: false)
        model.pause()
        await Task.yield()

        // Default state: no per-line dots, no 未过关 chip, no pass pill/button,
        // no ⌘↩ hint, footer reads "第 n / total 句".
        let locale = Locale(identifier: "zh-Hans")
        for (label, width, height) in [("pass-off-practice-1060", 1060.0, 760.0), ("pass-off-practice-880", 880.0, 590.0)] {
            for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let view = PracticeView(model: model)
                    .frame(width: width, height: height)
                    .environment(\.colorScheme, scheme)
                    .environment(\.locale, locale)
                let png = try XCTUnwrap(snapshot(view, size: NSSize(width: width, height: height)),
                                        "snapshot failed for \(label)-\(mode)")
                try png.write(to: output.appending(path: "\(label)-\(mode).png"))
            }
        }
        model.setViewMode(.calibrate)
        if let span = model.phrases[1].span {
            model.seekForCalibration(span.start + span.duration * 0.4, phraseID: model.phrases[1].id)
        }
        model.pause()
        await Task.yield()
        for (label, width, height) in [("pass-off-calibrate-1060", 1060.0, 760.0), ("pass-off-calibrate-880", 880.0, 590.0)] {
            let view = PracticeView(model: model)
                .frame(width: width, height: height)
                .environment(\.colorScheme, .light)
                .environment(\.locale, locale)
            let png = try XCTUnwrap(snapshot(view, size: NSSize(width: width, height: height)),
                                    "snapshot failed for \(label)")
            try png.write(to: output.appending(path: "\(label)-light.png"))
        }
        model.setViewMode(.practice)

        // Settings window: switch off (default) and on.
        for (state, enabled) in [("off", false), ("on", true)] {
            model.setTracksPass(enabled)
            await Task.yield()
            for (mode, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                let settings = ApplicationSettings(model: model, interfaceLanguage: .constant("zh-Hans"))
                    .environment(\.locale, locale)
                    .environment(\.colorScheme, scheme)
                let png = try XCTUnwrap(snapshot(settings, size: NSSize(width: 540, height: 640)),
                                        "snapshot failed for settings-\(state)-\(mode)")
                try png.write(to: output.appending(path: "settings-pass-\(state)-\(mode).png"))
            }
        }
    }

    private func snapshot(_ view: some View, size: NSSize) -> Data? {
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.contentView = hosting
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        hosting.wantsLayer = true
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = rep.representation(using: .png, properties: [:])
        window.orderOut(nil)
        return png
    }
}
