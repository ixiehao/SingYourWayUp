import Accelerate
import CoreML
import SingYourWayUpCore

/// Applies the model's stereo ratio mask to the original FFT coefficients.
final class SpleeterSpectrogram {
    static let frames = 512
    static let bins = 1536
    static let step = 1024
    static let shape = [1, 2, frames, bins]
    private static let fftSize = 4096
    private static let log2Size: vDSP_Length = 12
    private static let halfWindow = fftSize / 2
    private let setup: FFTSetup
    private let window = (0..<fftSize).map {
        0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(fftSize))
    }
    /// Every chunk accumulates the same squared window, so it is built once.
    private lazy var windowPower: [Float] = {
        let count = Self.frames * Self.step
        var power = [Float](repeating: 0, count: count + Self.fftSize)
        var squared = [Float](repeating: 0, count: Self.fftSize)
        window.withUnsafeBufferPointer { window in
            squared.withUnsafeMutableBufferPointer { squared in
                vDSP_vsq(window.baseAddress!, 1, squared.baseAddress!, 1, vDSP_Length(Self.fftSize))
            }
            power.withUnsafeMutableBufferPointer { power in
                let base = power.baseAddress!
                squared.withUnsafeBufferPointer { squared in
                    for frame in 0..<Self.frames {
                        let start = frame * Self.step
                        vDSP_vadd(base + start, 1, squared.baseAddress!, 1, base + start, 1, vDSP_Length(Self.fftSize))
                    }
                }
            }
        }
        return power
    }()

    init?() {
        guard let setup = vDSP_create_fftsetup(Self.log2Size, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func vocals(channels: UnsafePointer<UnsafeMutablePointer<Float>>, filled: Int, padding: Int,
                magnitude: MLMultiArray, features: MLFeatureProvider, model: MLModel) throws -> [Float] {
        let count = Self.frames * Self.step
        let fftSize = Self.fftSize
        let bins = Self.bins
        let length = vDSP_Length(bins)
        // Extra samples on both sides let the inverse transform retain the full first and last windows.
        let outputCount = count + Self.halfWindow * 2
        let spectrumCount = 2 * Self.frames * bins
        let voice = UnsafeMutablePointer<Float>.allocate(capacity: outputCount)
        let real = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        let imag = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        let realSpectrum = UnsafeMutablePointer<Float>.allocate(capacity: spectrumCount)
        let imagSpectrum = UnsafeMutablePointer<Float>.allocate(capacity: spectrumCount)
        let leftWeight = UnsafeMutablePointer<Float>.allocate(capacity: bins)
        let rightWeight = UnsafeMutablePointer<Float>.allocate(capacity: bins)
        let summed = UnsafeMutablePointer<Float>.allocate(capacity: bins)
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
        let magnitudes = UnsafeMutablePointer<Float>.allocate(capacity: bins)
        voice.initialize(repeating: 0, count: outputCount)
        real.initialize(repeating: 0, count: fftSize)
        imag.initialize(repeating: 0, count: fftSize)
        realSpectrum.initialize(repeating: 0, count: spectrumCount)
        imagSpectrum.initialize(repeating: 0, count: spectrumCount)
        leftWeight.initialize(repeating: 0, count: bins)
        rightWeight.initialize(repeating: 0, count: bins)
        summed.initialize(repeating: 0, count: bins)
        scratch.initialize(repeating: 0, count: fftSize)
        magnitudes.initialize(repeating: 0, count: bins)
        defer {
            for buffer in [voice, real, imag, realSpectrum, imagSpectrum,
                           leftWeight, rightWeight, summed, scratch, magnitudes] {
                buffer.deallocate()
            }
        }
        var split = DSPSplitComplex(realp: real, imagp: imag)
        var half: Float = 0.5
        var inverseSize: Float = Float(fftSize)

        try magnitude.withUnsafeMutableBytes { raw, strides in
            let values = raw.bindMemory(to: Float.self)
            for channel in 0..<2 {
                for frame in 0..<Self.frames {
                    if frame % 32 == 0 { try Task.checkCancellation() }
                    let start = frame * Self.step - Self.halfWindow - padding
                    vDSP_vclr(real, 1, vDSP_Length(fftSize))
                    vDSP_vclr(imag, 1, vDSP_Length(fftSize))
                    let from = max(0, -start)
                    let to = min(fftSize, filled - start)
                    if to > from {
                        window.withUnsafeBufferPointer { window in
                            vDSP_vmul(channels[channel] + start + from, 1, window.baseAddress! + from, 1,
                                      real + from, 1, vDSP_Length(to - from))
                        }
                    }
                    vDSP_fft_zip(setup, &split, 1, Self.log2Size, FFTDirection(FFT_FORWARD))
                    let row = (channel * Self.frames + frame) * bins
                    let offset = channel * strides[1] + frame * strides[2]
                    realSpectrum.advanced(by: row).update(from: real, count: bins)
                    imagSpectrum.advanced(by: row).update(from: imag, count: bins)
                    for bin in 0..<bins { magnitudes[bin] = hypot(real[bin], imag[bin]) }
                    if strides[3] == 1 {
                        values.baseAddress!.advanced(by: offset).update(from: magnitudes, count: bins)
                    } else {
                        for bin in 0..<bins { values[offset + bin * strides[3]] = magnitudes[bin] }
                    }
                }
            }
        }

        let prediction = try model.prediction(from: features)
        guard let mask = prediction.featureValue(for: "vocal_mask")?.multiArrayValue,
              mask.dataType == .float32, mask.shape.map(\.intValue) == Self.shape else {
            throw AlignmentError.inferenceFailed
        }
        let strides = mask.strides.map(\.intValue)
        try mask.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Float.self).baseAddress!
            let contiguous = strides[3] == 1
            for frame in 0..<Self.frames {
                if frame % 32 == 0 { try Task.checkCancellation() }
                let left = frame * bins
                let right = (Self.frames + frame) * bins
                let offset = frame * strides[2]
                // Each bin carries its own weight for the two channels.
                if contiguous {
                    vDSP_vmul(realSpectrum + left, 1, values + offset, 1, leftWeight, 1, length)
                    vDSP_vmul(realSpectrum + right, 1, values + offset + strides[1], 1, rightWeight, 1, length)
                    vDSP_vadd(leftWeight, 1, rightWeight, 1, summed, 1, length)
                    vDSP_vsmul(summed, 1, &half, real, 1, length)
                    vDSP_vmul(imagSpectrum + left, 1, values + offset, 1, leftWeight, 1, length)
                    vDSP_vmul(imagSpectrum + right, 1, values + offset + strides[1], 1, rightWeight, 1, length)
                    vDSP_vadd(leftWeight, 1, rightWeight, 1, summed, 1, length)
                    vDSP_vsmul(summed, 1, &half, imag, 1, length)
                } else {
                    for bin in 0..<bins {
                        let weightIndex = offset + bin * strides[3]
                        let l = values[weightIndex]
                        let r = values[weightIndex + strides[1]]
                        real[bin] = (realSpectrum[left + bin] * l + realSpectrum[right + bin] * r) * 0.5
                        imag[bin] = (imagSpectrum[left + bin] * l + imagSpectrum[right + bin] * r) * 0.5
                    }
                }
                for bin in 1..<bins {
                    real[fftSize - bin] = real[bin]
                    imag[fftSize - bin] = -imag[bin]
                }
                // The network covers the lower 1536 bins, up to about 16.5 kHz.
                vDSP_vclr(real + bins, 1, vDSP_Length(fftSize - 2 * bins + 1))
                vDSP_vclr(imag + bins, 1, vDSP_Length(fftSize - 2 * bins + 1))
                imag[0] = 0
                vDSP_fft_zip(setup, &split, 1, Self.log2Size, FFTDirection(FFT_INVERSE))
                let start = frame * Self.step
                window.withUnsafeBufferPointer { window in
                    vDSP_vmul(real, 1, window.baseAddress!, 1, scratch, 1, vDSP_Length(fftSize))
                }
                vDSP_vsdiv(scratch, 1, &inverseSize, scratch, 1, vDSP_Length(fftSize))
                vDSP_vadd(voice + start, 1, scratch, 1, voice + start, 1, vDSP_Length(fftSize))
            }
        }

        let power = windowPower
        return (0..<count).map { voice[Self.halfWindow + $0] / max(power[Self.halfWindow + $0], 0.001) }
    }
}
