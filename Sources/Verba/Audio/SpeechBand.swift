import Foundation

/// The loudness of speech in a chunk of sound, with what is not speech filtered out first.
///
/// A voice lives between a couple of hundred hertz and a few thousand. A washing machine, a
/// fan, traffic, the desk being knocked, live mostly below that, and hiss above it. Measured
/// on a dictation made with a washing machine running: between words the machine sat twenty
/// decibels under the voice across the whole spectrum, and another five to fifteen lower once
/// only the voice's band was kept. That is the difference between a light that follows the
/// words and one that follows the spin cycle.
///
/// Two second-order filters, high-pass and low-pass, in the form of the Audio EQ Cookbook.
/// Their state carries from one chunk to the next, so a chunk boundary is not a click.
struct SpeechBand {
    private var highPass: Biquad
    private var lowPass: Biquad

    init(sampleRate: Double, low: Double = 200, high: Double = 3_400) {
        highPass = Biquad(cutoff: low, sampleRate: sampleRate, highPass: true)
        lowPass = Biquad(cutoff: high, sampleRate: sampleRate, highPass: false)
    }

    /// Root mean square of the chunk, after filtering.
    mutating func rms(_ samples: UnsafeBufferPointer<Int16>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for sample in samples {
            let filtered = lowPass.run(highPass.run(Double(sample) / 32_768))
            sum += filtered * filtered
        }
        return (sum / Double(samples.count)).squareRoot()
    }

    private struct Biquad {
        private var b0 = 0.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        private var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0

        init(cutoff: Double, sampleRate: Double, highPass: Bool) {
            let omega = 2 * Double.pi * cutoff / sampleRate
            let alpha = sin(omega) / (2 * 0.7071)
            let cosine = cos(omega)
            let a0 = 1 + alpha
            if highPass {
                b0 = (1 + cosine) / 2 / a0
                b1 = -(1 + cosine) / a0
            } else {
                b0 = (1 - cosine) / 2 / a0
                b1 = (1 - cosine) / a0
            }
            b2 = b0
            a1 = -2 * cosine / a0
            a2 = (1 - alpha) / a0
        }

        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x
            y2 = y1; y1 = y
            return y
        }
    }
}
