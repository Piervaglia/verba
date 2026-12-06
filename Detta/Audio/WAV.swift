import Foundation

/// The 16 kHz mono PCM format Groq's Whisper endpoint expects. Sending anything
/// richer just makes the upload bigger without improving the transcript.
enum WAV {
    static let sampleRate = 16_000
    static let channels = 1
    static let bitsPerSample = 16

    /// Wraps raw little-endian Int16 samples in a canonical 44-byte RIFF header.
    static func file(pcm: Data) -> Data {
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8

        var header = Data(capacity: 44)
        header.append(ascii: "RIFF")
        header.append(le32: UInt32(36 + pcm.count))
        header.append(ascii: "WAVE")
        header.append(ascii: "fmt ")
        header.append(le32: 16)                       // PCM subchunk size
        header.append(le16: 1)                        // format: PCM
        header.append(le16: UInt16(channels))
        header.append(le32: UInt32(sampleRate))
        header.append(le32: UInt32(byteRate))
        header.append(le16: UInt16(blockAlign))
        header.append(le16: UInt16(bitsPerSample))
        header.append(ascii: "data")
        header.append(le32: UInt32(pcm.count))
        return header + pcm
    }

    /// Seconds of audio in a raw PCM buffer, used to skip empty recordings.
    static func duration(pcmBytes: Int) -> Double {
        Double(pcmBytes) / Double(sampleRate * channels * bitsPerSample / 8)
    }

    /// How much of a recording has a voice in it, 0 to 1: the share of its 50 ms stretches
    /// that stand clear of its own quietest tenth. What tells a recording that came back with
    /// no text because nothing was said from one that someone spoke into for half a minute.
    ///
    /// Measured on this Mac's own archive: speech sat between 0.23 and 0.84, the one empty
    /// recording at 0. The microphone is quiet (speech around 0.004 of full scale, the room
    /// at 0.0003), so a fixed threshold set by ear called forty-four seconds of talk silent.
    static func voicedShare(pcm: Data) -> Double {
        let window = sampleRate / 20
        let samples = pcm.count / 2
        guard samples >= window else { return 0 }
        var levels: [Double] = []
        levels.reserveCapacity(samples / window)
        pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var start = 0
            while start + window <= samples {
                var sum = 0.0
                for index in start..<start + window {
                    // Read unaligned: a slice of a WAV starts 44 bytes into its buffer.
                    let value = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32_768
                    sum += value * value
                }
                levels.append((sum / Double(window)).squareRoot())
                start += window
            }
        }
        guard !levels.isEmpty else { return 0 }
        let floor = levels.sorted()[levels.count / 10]
        let threshold = max(3 * floor, 0.0015)
        return Double(levels.filter { $0 > threshold }.count) / Double(levels.count)
    }
}

private extension Data {
    mutating func append(ascii: String) { append(contentsOf: Array(ascii.utf8)) }
    mutating func append(le16: UInt16) { append(contentsOf: Swift.withUnsafeBytes(of: le16.littleEndian, Array.init)) }
    mutating func append(le32: UInt32) { append(contentsOf: Swift.withUnsafeBytes(of: le32.littleEndian, Array.init)) }
}
