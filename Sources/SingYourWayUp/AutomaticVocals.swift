import AVFoundation
import CoreML
import Foundation
import SingYourWayUpCore

/// Separates a temporary vocal reference on the original song's sample timeline.
enum AutomaticVocals {
    private static let sampleRate = 44_100.0
    private static let segment = SpleeterSpectrogram.frames * SpleeterSpectrogram.step
    private static let overlap = 64 * SpleeterSpectrogram.step
    private static let hop = segment - overlap

    static var modelURL: URL? {
        if let path = ApplicationIdentity.environment["SINGYOURWAYUP_VOCAL_MODEL"] {
            let model = URL(fileURLWithPath: path)
            if model.lastPathComponent == VocalModelDownload.installedName,
               FileManager.default.fileExists(atPath: model.path) { return model }
        }
        return VocalModelDownload.installedModel(in: DependencyPaths.profile)
    }

    static func loadModel(at url: URL) async throws -> MLModel {
        // SINGYOURWAYUP_VOCAL_MODEL is a local diagnostic override that already skips
        // the installed layout. Installed copies must match the pinned digests
        // before Core ML parses them: a damaged architecture file aborts the
        // process instead of throwing, while a rejected model falls back to the
        // original mix.
        let override = ApplicationIdentity.environment["SINGYOURWAYUP_VOCAL_MODEL"].map { URL(fileURLWithPath: $0) }
        if override?.standardizedFileURL != url.standardizedFileURL, !VocalModelDownload.isIntact(url) {
            throw AlignmentError.modelDamaged
        }
        let model = try await MLModel.load(contentsOf: url, configuration: MLModelConfiguration())
        let input = model.modelDescription.inputDescriptionsByName["magnitude"]?.multiArrayConstraint
        let output = model.modelDescription.outputDescriptionsByName["vocal_mask"]?.multiArrayConstraint
        guard input?.shape.map(\.intValue) == SpleeterSpectrogram.shape, input?.dataType == .float32,
              output?.shape.map(\.intValue) == SpleeterSpectrogram.shape, output?.dataType == .float32 else {
            throw AlignmentError.modelDamaged
        }
        return model
    }

    static func separate(_ audio: URL, modelURL: URL, in directory: URL,
                         progress: (Double) -> Void) async throws -> URL {
        let model = try await loadModel(at: modelURL)
        let input = try AVAudioFile(forReading: audio)
        let source = try stereoPCM(input, in: directory)
        let url = directory.appending(path: "automatic-vocals.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let output = try AVAudioFile(forWriting: url,
                                     settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                                                AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                                                AVLinearPCMBitDepthKey: 16],
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let magnitude = try MLMultiArray(shape: SpleeterSpectrogram.shape.map { NSNumber(value: $0) }, dataType: .float32)
        let features = try MLDictionaryFeatureProvider(dictionary: ["magnitude": MLFeatureValue(multiArray: magnitude)])
        guard let stft = SpleeterSpectrogram() else { throw AlignmentError.inferenceFailed }
        guard let chunk = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(segment)),
              let chunkSamples = chunk.floatChannelData,
              let writing = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hop)),
              let samples = writing.floatChannelData?[0]
        else { throw AlignmentError.noAudio }

        // Add context before frame zero, then discard it while writing the output.
        let prefix = overlap / 2
        let songFrames = Int(source.length)
        let paddedLength = songFrames + prefix
        var previousTail = [Float](repeating: 0, count: overlap)
        var start = 0
        while start < paddedLength {
            try Task.checkCancellation()
            try autoreleasepool {
                let fileStart = max(0, start - prefix)
                let pad = max(0, prefix - start)
                let available = min(segment - pad, songFrames - fileStart)
                guard available > 0 else { throw AlignmentError.noAudio }
                source.framePosition = AVAudioFramePosition(fileStart)
                try source.read(into: chunk, frameCount: AVAudioFrameCount(available))
                let filled = Int(chunk.frameLength)
                let voice = try stft.vocals(channels: chunkSamples, filled: filled, padding: pad,
                                           magnitude: magnitude, features: features, model: model)
                guard voice.allSatisfy(\.isFinite) else { throw AlignmentError.inferenceFailed }
                let firstFrame = max(0, prefix - start)
                let stop = min(hop, paddedLength - start)
                for frame in firstFrame..<stop {
                    let restored = voice[frame]
                    if start > 0 && frame < overlap {
                        let fade = min(1, max(0, (Float(frame) / Float(overlap) - 0.25) * 2))
                        samples[frame - firstFrame] = restored * fade + previousTail[frame] * (1 - fade)
                    } else {
                        samples[frame - firstFrame] = restored
                    }
                }
                previousTail.replaceSubrange(previousTail.indices, with: voice.suffix(overlap))
                writing.frameLength = AVAudioFrameCount(stop - firstFrame)
                try output.write(from: writing)
            }
            start += hop
            progress(min(1, Double(start) / Double(paddedLength)))
        }
        return url
    }

    static func stereoPCM(_ input: AVAudioFile, in directory: URL) throws -> AVAudioFile {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        // Use a seekable PCM file even when a compressed input already processes as 44.1 kHz stereo.
        if input.processingFormat == format, input.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM {
            return input
        }
        guard let converter = AVAudioConverter(from: input.processingFormat, to: format),
              let source = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384),
              let stereo = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384)
        else { throw AlignmentError.noAudio }
        if input.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }

        let url = directory.appending(path: "mix-44k.wav")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                                           AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
            let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            while true {
                try Task.checkCancellation()
                var readError: Error?
                var conversionError: NSError?
                let status = converter.convert(to: stereo, error: &conversionError) { count, status in
                    let remaining = input.length - input.framePosition
                    let requested = min(remaining, Int64(count), Int64(source.frameCapacity))
                    guard requested > 0 else {
                        status.pointee = .endOfStream
                        return nil
                    }
                    do {
                        try input.read(into: source, frameCount: AVAudioFrameCount(requested))
                        status.pointee = source.frameLength == 0 ? .endOfStream : .haveData
                        return source.frameLength == 0 ? nil : source
                    } catch {
                        let failure = error as NSError
                        if failure.domain != NSOSStatusErrorDomain || failure.code != -39 { readError = error }
                        status.pointee = .endOfStream
                        return nil
                    }
                }
                if let readError { throw readError }
                if status == .error { throw conversionError ?? AlignmentError.noAudio as NSError }
                if stereo.frameLength > 0 { try writer.write(from: stereo) }
                if status == .endOfStream { break }
                guard stereo.frameLength > 0 else { throw AlignmentError.noAudio }
            }
        }
        return try AVAudioFile(forReading: url)
    }
}
