import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class OnlineLyricsTests: XCTestCase {
    func testSearchChecksResponseAndOrdersPlayableResultsByRecordingLength() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let results = try await OnlineLyrics.search(title: "春 & 夏", artist: "A+B", duration: 240, session: session).matches
        XCTAssertEqual(results.map(\.id), [2, 1])
        XCTAssertEqual(results.map { $0.file?.suffix }, ["lrc", "txt"])
        XCTAssertEqual(try results.first?.download(for: 240, localTitle: "春 & 夏").suffix, "lrc")
        do {
            _ = try await OnlineLyrics.search(title: "rate limit", artist: "", duration: 240, session: session)
            XCTFail("A throttled request should report the limit.")
        } catch OnlineLyricsError.rateLimited {}
        let fallback = try await OnlineLyrics.search(title: "像风一样自由", artist: "许巍", duration: 238, session: session).matches
        XCTAssertEqual(fallback.map(\.id), [5, 4])
        XCTAssertTrue(fallback.allSatisfy(\.recordingUnverified))
        XCTAssertEqual(try fallback.first?.download(for: 238, localTitle: "像风一样自由").suffix, "txt")
    }

    func testOversizedOrForeignResponseIsRejectedWithoutTrustingRedirects() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for title in ["too large", "foreign host", "insecure scheme"] {
            do {
                _ = try await OnlineLyrics.search(title: title, artist: "Singer", duration: 240, session: session)
                XCTFail("Expected unavailable for \(title)")
            } catch OnlineLyricsError.unavailable {
            } catch {
                XCTFail("Unexpected error for \(title): \(error)")
            }
        }
    }

    func testInstrumentalRecordingDoesNotFallBackToAnUnrelatedSong() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let results = try await OnlineLyrics.search(title: "The Game Is On", artist: "David Arnold / Michael Price",
                                                    duration: 220.827, session: session)
        XCTAssertTrue(results.instrumental)
        XCTAssertTrue(results.matches.isEmpty)

        let live = try await OnlineLyrics.search(title: "The Game Is On", artist: "David Arnold / Michael Price",
                                                 duration: 220.827, localTitle: "The Game Is On (Live)", session: session)
        XCTAssertFalse(live.instrumental)
        XCTAssertEqual(live.matches.map(\.id), [21])
        XCTAssertEqual(try live.matches.first?.download(for: 220.827, localTitle: "The Game Is On (Live)").suffix, "txt")
    }

    func testConflictingInstrumentalAndVocalEntriesRequireLocalAlignment() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let results = try await OnlineLyrics.search(title: "Two recordings", artist: "Singer", duration: 180, session: session)
        XCTAssertFalse(results.instrumental)
        XCTAssertEqual(results.matches.map(\.id), [24])
        XCTAssertEqual(try results.matches.first?.download(for: 180, localTitle: "Two recordings").suffix, "txt")
    }

    @MainActor
    func testSelectedResultUsesTheOriginalAudioDirectoryAndPreservesAnExistingSidecar() async throws {
        let root = URL.temporaryDirectory.appending(path: "SingYourWayUp-Online-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "春 & 夏.wav")
        let profile = root.appending(path: "profile")
        let decoded = try prepareAudio(in: profile)
        try FileManager.default.copyItem(at: decoded, to: source)
        let id = try AudioFeatures.fingerprint(source)
        var song = Song(id: id, audioURL: decoded, duration: 6)
        song.sourceAudioURL = source
        var library = Library()
        library.songs = [song]
        library.current = id
        try library.save(to: profile.appending(path: "Library.json"))
        let model = PracticeModel(profile: profile)
        defer { model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }

        let timed = OnlineLyric(id: 1, trackName: "春 & 夏", artistName: "A+B", albumName: nil,
                               duration: 6, instrumental: false, plainLyrics: nil,
                               syncedLyrics: "[00:01.00]小路\n[00:03.00]微风")
        let destination = root.appending(path: "春 & 夏.lrc")
        let existing = Data("[00:01.01]原本的词\n".utf8)
        try existing.write(to: destination)
        XCTAssertThrowsError(try model.saveOnlineLyrics(timed, for: id))
        XCTAssertEqual(try Data(contentsOf: destination), existing)
        XCTAssertNil(model.song?.lyrics)
        try FileManager.default.removeItem(at: destination)

        XCTAssertThrowsError(try model.saveOnlineLyrics(timed, for: "another track"))
        let placeholder = Data([0xff, 0xfe]) + Data("[00:00.00]纯音乐，请欣赏\n".utf16.flatMap {
            [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)]
        })
        try placeholder.write(to: destination)
        model.importLyrics(destination)
        XCTAssertNotNil(model.song?.lyrics)
        XCTAssertTrue(model.phrases.isEmpty)
        try existing.write(to: destination)
        XCTAssertThrowsError(try model.saveOnlineLyrics(timed, for: id))
        XCTAssertEqual(try Data(contentsOf: destination), existing)
        try placeholder.write(to: destination)
        model.coding = .shiftJIS
        try model.saveOnlineLyrics(timed, for: id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.appending(path: "cache.lrc").path))
        XCTAssertEqual(model.phrases.map(\.text), ["小路", "微风"])
        XCTAssertEqual(model.phrases.first?.span?.start, 1)
        XCTAssertEqual(try Library.load(from: model.storeURL).songs.first?.lyrics?.filename, "春 & 夏.lrc")
        XCTAssertEqual(try Data(contentsOf: root.appending(path: "春 & 夏.original.lrc")), placeholder)
    }

    func testShortRecordingRejectsMislabelledFullLengthLyrics() {
        let mislabeled = OnlineLyric(id: 3, trackName: "Example", artistName: "Singer", albumName: nil,
                                    duration: 60, instrumental: false, plainLyrics: "First line\nLast line",
                                    syncedLyrics: "[00:22.10]First line\n[03:38.50]Last line")
        XCTAssertThrowsError(try mislabeled.download(for: 60.02, localTitle: "Example")) {
            guard case OnlineLyricsError.inconsistentTiming = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    func testAnotherVersionDownloadsLyricsWithoutItsForeignTimestamps() throws {
        let otherVersion = OnlineLyric(id: 4, trackName: "Example", artistName: "Singer", albumName: nil,
                                      duration: 244, instrumental: false, plainLyrics: nil,
                                      syncedLyrics: "[00:23.11]First line\n[03:45.03]Last line\n[04:04.00]")
        let text = try otherVersion.download(for: 280, localTitle: "Example")
        XCTAssertEqual(text.suffix, "txt")
        XCTAssertEqual(text.text, "First line\nLast line")
        XCTAssertEqual(try otherVersion.download(for: 244, localTitle: "Example").suffix, "lrc")
        XCTAssertEqual(try otherVersion.download(for: 244, localTitle: "Example (Live)").suffix, "txt")
        XCTAssertEqual(OnlineLyrics.searchTitle("Song (2007日本中华年纪念音乐会)"), "Song")
    }

    func testTimingCopiedFromAShorterVersionFallsBackToTXT() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LyricsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let results = try await OnlineLyrics.search(title: "Shared timings", artist: "Singer", duration: 281, session: session).matches
        let resultsByID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        let copied = try XCTUnwrap(resultsByID[12])
        XCTAssertTrue(copied.usesDifferentTiming(duration: 281, localTitle: copied.trackName))
        let download = try copied.download(for: 281, localTitle: copied.trackName)
        XCTAssertEqual(download.suffix, "txt")
        XCTAssertEqual(download.text, "First line\nLast line")

        for id in [11, 13, 14, 16] {
            let duration = try XCTUnwrap(resultsByID[id]?.duration)
            let sameRecording = try await OnlineLyrics.search(title: "Shared timings", artist: "Singer", duration: duration, session: session)
            let match = try XCTUnwrap(sameRecording.matches.first { $0.id == id })
            XCTAssertFalse(match.usesDifferentTiming(duration: duration, localTitle: match.trackName), "Result \(id)")
            XCTAssertEqual(try match.download(for: duration, localTitle: match.trackName).suffix, "lrc", "Result \(id)")
        }
    }

    @MainActor
    func testUntimedResultSavesAsTXTWithoutInventingTiming() async throws {
        let root = URL.temporaryDirectory.appending(path: "SingYourWayUp-Online-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let track = try prepareAudio(in: root)
        let model = PracticeModel(profile: root.appending(path: "profile"))
        defer { model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }
        model.ingest([track])
        await model.loadJob?.value
        let id = try XCTUnwrap(model.song?.id)
        let plain = OnlineLyric(id: 2, trackName: "Example", artistName: "Example", albumName: nil,
                               duration: 6, instrumental: false, plainLyrics: "Follow the light\nWalk along the sea",
                               syncedLyrics: nil)
        try model.saveOnlineLyrics(plain, for: id)
        XCTAssertEqual(model.song?.lyrics?.filename, "cache.txt")
        XCTAssertEqual(model.phrases.count, 2)
        XCTAssertTrue(model.phrases.allSatisfy { $0.span == nil })
        XCTAssertEqual(try String(contentsOf: root.appending(path: "cache.txt"), encoding: .utf8),
                       "Follow the light\nWalk along the sea\n")
    }

    @MainActor
    func testDownloadedTXTIsDiscoveredAlongsideAnEmptyLRC() async throws {
        let root = URL.temporaryDirectory.appending(path: "SingYourWayUp-Online-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let track = try prepareAudio(in: root)
        let emptyLRC = track.deletingPathExtension().appendingPathExtension("lrc")
        let placeholder = Data("[00:00.00]纯音乐，请欣赏\n".utf8)
        try placeholder.write(to: emptyLRC)

        func ingest(_ urls: [URL], into profile: String) async -> PracticeModel {
            let model = PracticeModel(profile: root.appending(path: profile))
            model.ingest(urls)
            await model.loadJob?.value
            return model
        }

        let original = await ingest([track], into: "original-profile")
        XCTAssertEqual(original.song?.lyrics?.filename, "cache.lrc")
        XCTAssertTrue(original.phrases.isEmpty)
        let id = try XCTUnwrap(original.song?.id)
        let plain = OnlineLyric(id: 5, trackName: "Example", artistName: "Singer", albumName: nil,
                               duration: 6, instrumental: false, plainLyrics: "Follow the light\nWalk along the sea",
                               syncedLyrics: nil)
        try original.saveOnlineLyrics(plain, for: id)
        original.previewJob?.cancel()
        original.cancelAlignment()
        original.audio.unload()

        let single = await ingest([track], into: "fresh-single-profile")
        XCTAssertEqual(single.song?.lyrics?.filename, "cache.txt")
        XCTAssertEqual(single.phrases.count, 2)
        single.previewJob?.cancel()
        single.cancelAlignment()
        single.audio.unload()

        let other = try prepareAudio(in: root.appending(path: "second-track"), frames: 90_000)
        let batch = await ingest([track, other], into: "fresh-batch-profile")
        XCTAssertEqual(batch.library.songs.first(where: { $0.id == id })?.lyrics?.filename, "cache.txt")
        XCTAssertEqual(batch.batchResult?.paired, 1)
        XCTAssertTrue(batch.batchResult?.unreadable.isEmpty == true)
        batch.previewJob?.cancel()
        batch.cancelAlignment()
        batch.audio.unload()

        let explicit = await ingest([track, emptyLRC], into: "explicit-profile")
        defer { explicit.previewJob?.cancel(); explicit.cancelAlignment(); explicit.audio.unload() }
        XCTAssertEqual(explicit.song?.lyrics?.filename, "cache.lrc")
        XCTAssertTrue(explicit.phrases.isEmpty)
        XCTAssertEqual(try Data(contentsOf: emptyLRC), placeholder)
    }

    private func prepareAudio(in root: URL, frames: AVAudioFrameCount = 96_000) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let audio = root.appending(path: "cache.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        samples.initialize(repeating: 0, count: Int(frames))
        buffer.frameLength = frames
        let file = try AVAudioFile(forWriting: audio, settings: format.settings)
        try file.write(from: buffer)
        return audio
    }
}

private final class LyricsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            XCTFail("Invalid lyric search request")
            return
        }
        XCTAssertEqual(query.host, "lrclib.net")
        XCTAssertEqual(query.path, "/api/search")
        XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("SingYourWayUp/") == true)
        let title = query.queryItems?.first?.value
        let limited = title == "rate limit"
        if title == "too large" {
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: 9 * 1024 * 1024))
            client?.urlProtocolDidFinishLoading(self)
            return
        } else if title == "foreign host" || title == "insecure scheme" {
            let target = title == "foreign host" ? "https://example.com/api/search" : "http://lrclib.net/api/search"
            let response = HTTPURLResponse(url: URL(string: target)!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("[]".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        } else if title == "像风一样自由" {
            let hasArtist = query.queryItems?.last?.name == "artist_name"
            let data = hasArtist ? "[]" : #"""
                [
                  {"id":4,"trackName":"像风一样自由","artistName":"Another singer","duration":238,"plainLyrics":"A line"},
                  {"id":5,"trackName":"像风一样自由","artistName":"Xu Wei","duration":221,"syncedLyrics":"[00:01.00]A line"}
                ]
                """#
            respond(with: data, status: 200, for: url)
            return
        } else if title == "Shared timings" {
            respond(with: #"""
                [
                  {"id":11,"trackName":"Shared timings","artistName":"Singer","duration":192,"syncedLyrics":"[00:02.31]First line\n[02:43.75]Last line"},
                  {"id":12,"trackName":"Shared timings","artistName":"Singer","duration":281,"syncedLyrics":"[00:02.31]First line\r\n[02:43.75]Last line"},
                  {"id":13,"trackName":"Shared timings","artistName":"Singer","duration":210,"syncedLyrics":"[00:02.31]First line\n[02:43.75]Last line"},
                  {"id":14,"trackName":"Shared timings","artistName":"Singer","duration":281,"syncedLyrics":"[00:02.31]First line\n[02:44.01]Last line"},
                  {"id":15,"trackName":"Shared timings","artistName":"Singer","duration":192,"syncedLyrics":"[00:02.31]First line\n[03:23.00]Last line"},
                  {"id":16,"trackName":"Shared timings","artistName":"Singer","duration":281,"syncedLyrics":"[00:02.31]First line\n[03:23.00]Last line"}
                ]
                """#, status: 200, for: url)
            return
        } else if title == "The Game Is On" {
            let hasArtist = query.queryItems?.count == 2
            let data = hasArtist ? #"""
                [
                  {"id":21,"trackName":"The Game Is On","artistName":"Different Artist","duration":220,"syncedLyrics":"[00:01.00]Different song"},
                  {"id":22,"trackName":"A Whole Other Song","artistName":"David Arnold / Michael Price","duration":220,"syncedLyrics":"[00:01.00]Unrelated song"}
                ]
                """# : #"""
                [
                  {"id":20,"trackName":"The Game Is On","artistName":"David Arnold & Michael Price","duration":221,"instrumental":true},
                  {"id":21,"trackName":"The Game Is On","artistName":"Different Artist","duration":220,"syncedLyrics":"[00:01.00]Different song"}
                ]
                """#
            respond(with: data, status: 200, for: url)
            return
        } else if title == "Two recordings" {
            respond(with: #"""
                [
                  {"id":23,"trackName":"Two recordings","artistName":"Singer","duration":180,"instrumental":true},
                  {"id":24,"trackName":"Two recordings","artistName":"Singer","duration":180,"syncedLyrics":"[00:01.00]First line"}
                ]
                """#, status: 200, for: url)
            return
        } else if !limited {
            XCTAssertEqual(query.queryItems, [.init(name: "track_name", value: "春 & 夏"), .init(name: "artist_name", value: "A+B")])
            XCTAssertTrue(query.percentEncodedQuery?.contains("A%2BB") == true)
        }
        respond(with: #"""
          [
            {"id":1,"trackName":"春 & 夏","artistName":"A+B","duration":260,"plainLyrics":"A line"},
            {"id":2,"trackName":"春 & 夏","artistName":"A+B","duration":240,"syncedLyrics":"[00:01.00]A line"},
            {"id":2,"trackName":"春 & 夏","artistName":"A+B","duration":240,"syncedLyrics":"[00:01.00]A line"},
            {"id":3,"trackName":"春 & 夏","artistName":"A+B","duration":242,"instrumental":true,"albumName":"Festival Live"}
          ]
          """#, status: limited ? 429 : 200, for: url)
    }

    private func respond(with text: String, status: Int, for url: URL) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
