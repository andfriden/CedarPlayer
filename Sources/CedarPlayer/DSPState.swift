import Foundation

/// User-facing DSP rack state, persisted independently from the graphic EQ.
struct DSPState: Codable, Equatable {
    var bypass = false
    var trebleEnhance = false
    var dynamicBass = false

    var stereoEnhance = false
    var stereoWidth = 1.0
    var stereoToMono = false

    var lowPassEnabled = false
    var lowPassFrequency = 10000.0
    var lowPassQ = 0.5

    var highPassEnabled = false
    var highPassFrequency = 100.0
    var highPassQ = 0.5

    var notchEnabled = false
    var notchFrequency = 1000.0
    var notchQ = 0.5

    var reverbEnabled = false
    var reverbRoom = 0.5
    var reverbWet = 0.25

    static func clamped(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    func sanitized() -> DSPState {
        var copy = self
        copy.stereoWidth = Self.clamped(copy.stereoWidth, 0...2)
        copy.lowPassFrequency = Self.clamped(copy.lowPassFrequency, 20...20000)
        copy.lowPassQ = Self.clamped(copy.lowPassQ, 0.1...10)
        copy.highPassFrequency = Self.clamped(copy.highPassFrequency, 20...20000)
        copy.highPassQ = Self.clamped(copy.highPassQ, 0.1...10)
        copy.notchFrequency = Self.clamped(copy.notchFrequency, 20...20000)
        copy.notchQ = Self.clamped(copy.notchQ, 0.1...10)
        copy.reverbRoom = Self.clamped(copy.reverbRoom, 0...1)
        copy.reverbWet = Self.clamped(copy.reverbWet, 0...1)
        return copy
    }
}
