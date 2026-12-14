import AVFoundation

enum ExportFormat: String, CaseIterable, Identifiable {
    case m4a, alac, wav, aiff, flac
    var id: String { rawValue }

    var ext: String {
        switch self { case .m4a, .alac: "m4a"; case .wav: "wav"; case .aiff: "aiff"; case .flac: "flac" }
    }
    var label: String {
        switch self {
        case .m4a: "AAC · .m4a"
        case .alac: "Apple Lossless · .m4a"
        case .wav: "WAV · .wav"
        case .aiff: "AIFF · .aiff"
        case .flac: "FLAC · .flac"
        }
    }
    var hint: String {
        switch self {
        case .m4a: String(localized: "Lightweight, great for sharing")
        case .alac: String(localized: "Lossless, smaller than WAV")
        case .wav: String(localized: "Uncompressed, maximum compatibility")
        case .aiff: String(localized: "Uncompressed, Apple standard")
        case .flac: String(localized: "Lossless, open format")
        }
    }

    func settings(rate: Double, channels: Int) -> [String: Any] {
        let ch = max(1, min(channels, 2))
        var s: [String: Any] = [AVSampleRateKey: rate, AVNumberOfChannelsKey: ch]
        switch self {
        case .m4a:
            s[AVFormatIDKey] = kAudioFormatMPEG4AAC
            s[AVEncoderBitRateKey] = 192_000 * ch / 2
        case .alac:
            s[AVFormatIDKey] = kAudioFormatAppleLossless
            s[AVEncoderBitDepthHintKey] = 16
        case .flac:
            s[AVFormatIDKey] = kAudioFormatFLAC
            s[AVEncoderBitDepthHintKey] = 16
        case .wav, .aiff:
            s[AVFormatIDKey] = kAudioFormatLinearPCM
            s[AVLinearPCMBitDepthKey] = 16
            s[AVLinearPCMIsFloatKey] = false
            s[AVLinearPCMIsBigEndianKey] = (self == .aiff)
            s[AVLinearPCMIsNonInterleaved] = false
        }
        return s
    }
}

enum AudioExporter {
    /// Picos normalizados (0...1) por tramo, para dibujar la onda, y duración en segundos.
    static func peaks(url: URL, buckets: Int) throws -> (peaks: [Float], duration: Double) {
        let file = try AVAudioFile(forReading: url)
        let total = max(file.length, 1)
        var out = [Float](repeating: 0, count: buckets)
        let chunk: AVAudioFrameCount = 16_384
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return (out, 0) }
        var pos: Int64 = 0
        while pos < file.length {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            if let data = buf.floatChannelData {
                for i in 0..<n {
                    var m: Float = 0
                    for c in 0..<Int(buf.format.channelCount) { m = max(m, abs(data[c][i])) }
                    let b = min(buckets - 1, Int((pos + Int64(i)) * Int64(buckets) / total))
                    out[b] = max(out[b], m)
                }
            }
            pos += Int64(n)
        }
        let top = max(out.max() ?? 1, 0.05)
        return (out.map { $0 / top }, Double(file.length) / file.processingFormat.sampleRate)
    }

    /// Recorta [start, end] (segundos) del origen y lo escribe en `dest` con el formato elegido.
    static func export(source: URL, start: Double, end: Double, format: ExportFormat, to dest: URL) throws {
        let src = try AVAudioFile(forReading: source)
        let fmt = src.processingFormat
        let first = AVAudioFramePosition(max(0, start) * fmt.sampleRate)
        let last = min(src.length, AVAudioFramePosition(end * fmt.sampleRate))
        guard last > first else { throw WavezError.exportFailed }
        src.framePosition = first
        var remaining = AVAudioFrameCount(last - first)
        guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 32_768) else { throw WavezError.exportFailed }
        let dst = try AVAudioFile(forWriting: dest, settings: format.settings(rate: fmt.sampleRate, channels: Int(fmt.channelCount)),
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        while remaining > 0 {
            try src.read(into: buf, frameCount: min(32_768, remaining))
            if buf.frameLength == 0 { break }
            try dst.write(from: buf)
            remaining -= buf.frameLength
        }
    }

    static func uniqueURL(in folder: URL, base: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(n).\(ext)"); n += 1
        }
        return url
    }
}
