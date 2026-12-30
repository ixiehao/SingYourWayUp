import Foundation

public struct PitchPoint: Sendable, Equatable {
    public var time: Double
    public var frequency: Double
    public var confidence: Double

    public init(time: Double, frequency: Double, confidence: Double) {
        self.time = time
        self.frequency = frequency
        self.confidence = confidence
    }
}

public enum PitchDetector {
    public static func estimate(_ samples: [Float], rate: Double, time: Double) -> PitchPoint? {
        guard rate >= 6_000, samples.count >= Int(rate * 0.026),
              samples.allSatisfy({ $0.isFinite }) else { return nil }
        let mean = samples.reduce(0, +) / Float(samples.count)
        let rms = sqrt(samples.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(samples.count))
        guard rms >= 0.008 else { return nil }
        let minLag = max(2, Int(rate / 1050))
        let maxLag = min(samples.count / 2 - 1, Int(rate / 65))
        guard maxLag > minLag + 2 else { return nil }
        let comparisonCount = samples.count - maxLag
        var cumulative = 0.0
        var difference = [Double](repeating: 1, count: maxLag + 1)
        for lag in 1...maxLag {
            var error: Float = 0
            for index in 0..<comparisonCount {
                let delta = samples[index] - samples[index + lag]
                error += delta * delta
            }
            cumulative += Double(error)
            if cumulative > 0 { difference[lag] = Double(error) * Double(lag) / cumulative }
        }
        var lag = minLag
        while lag < maxLag - 1 && !(difference[lag] < 0.18 && difference[lag + 1] >= difference[lag]) { lag += 1 }
        guard lag < maxLag - 1 else { return nil }
        let before = difference[lag - 1]
        let center = difference[lag]
        let after = difference[lag + 1]
        let curvature = before - 2 * center + after
        let delta = curvature > 0 ? 0.5 * (before - after) / curvature : 0
        let frequency = rate / (Double(lag) + max(-0.5, min(0.5, delta)))
        return PitchPoint(time: time, frequency: frequency, confidence: 1 - center)
    }

    public static func cents(from reference: Double, to measured: Double) -> Double {
        1200 * log2(measured / reference)
    }
}
