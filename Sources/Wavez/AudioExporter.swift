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
    /// Picos normalizados (0...1), `perSecond` por segundo de audio, y duración en segundos.
    static func peaks(url: URL, perSecond: Double) throws -> (peaks: [Float], duration: Double) {
        let file = try AVAudioFile(forReading: url)
        let total = max(file.length, 1)
        let seconds = Double(file.length) / file.processingFormat.sampleRate
        let buckets = max(1, min(400_000, Int(seconds * perSecond)))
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

    /// Duración (s) del fundido cruzado en cada unión entre tramos consecutivos. Con tempo conocido se redondea
    /// a pulsos enteros para que el ritmo no se descuadre. Nunca supera la mitad de ninguno de los dos tramos.
    static func crossfadeLengths(ranges: [ClosedRange<Double>], maxLength: Double, period: Double?) -> [Double] {
        guard ranges.count > 1 else { return [] }
        return (0..<ranges.count - 1).map { i in
            guard maxLength > 0 else { return 0 }
            let a = ranges[i].upperBound - ranges[i].lowerBound
            let b = ranges[i + 1].upperBound - ranges[i + 1].lowerBound
            var l = min(maxLength, a / 2, b / 2)
            if let p = period, p > 0 { l = (l / p + 1e-6).rounded(.down) * p }
            return l >= 0.02 ? l : 0
        }
    }

    /// Escribe en `dest` la concatenación de `ranges` (segundos) del origen, en el formato elegido.
    /// `joins[i] > 0` solapa el final del tramo i con el principio del i+1 con un fundido de potencia constante
    /// (solo con audio que se conserva); si es 0, la unión lleva un fundido de 5 ms para evitar chasquidos.
    static func export(source: URL, ranges: [ClosedRange<Double>], joins: [Double] = [], format: ExportFormat, to dest: URL) throws {
        let src = try AVAudioFile(forReading: source)
        let fmt = src.processingFormat
        let sr = fmt.sampleRate
        let channels = Int(fmt.channelCount)
        let spans: [(first: Int64, last: Int64)] = ranges.compactMap {
            let first = Int64(max(0, $0.lowerBound) * sr)
            let last = min(src.length, Int64($0.upperBound * sr))
            return last > first ? (first, last) : nil
        }
        guard !spans.isEmpty, spans.count == ranges.count, let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 32_768) else { throw WavezError.exportFailed }
        let cross: [Int64] = (0..<spans.count - 1).map { i in
            guard joins.count == spans.count - 1 else { return 0 }
            let frames = Int64(joins[i] * sr)
            return min(frames, (spans[i].last - spans[i].first) / 2, (spans[i + 1].last - spans[i + 1].first) / 2)
        }
        let dst = try AVAudioFile(forWriting: dest, settings: format.settings(rate: sr, channels: channels),
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        let fade = max(1, Int(sr * 0.005))

        /// Copia [first, last) y, si se pide, aplica un fundido corto al principio o al final.
        func writeBody(_ first: Int64, _ last: Int64, fadeIn: Bool, fadeOut: Bool) throws {
            guard last > first else { return }
            src.framePosition = first
            let total = Int(last - first)
            var done = 0
            while done < total {
                try src.read(into: buf, frameCount: AVAudioFrameCount(min(32_768, total - done)))
                let len = Int(buf.frameLength)
                if len == 0 { break }
                if (fadeIn || fadeOut), let data = buf.floatChannelData {
                    for i in 0..<len {
                        let pos = done + i
                        var g: Float = 1
                        if fadeIn && pos < fade { g = min(g, Float(pos) / Float(fade)) }
                        if fadeOut && pos >= total - fade { g = min(g, Float(total - 1 - pos) / Float(fade)) }
                        if g < 1 { for c in 0..<channels { data[c][i] *= g } }
                    }
                }
                try dst.write(from: buf)
                done += len
            }
        }

        /// Mezcla con potencia constante el final de un tramo (aStart) y el principio del siguiente (bStart).
        func writeCrossfade(aStart: Int64, bStart: Int64, frames: Int) throws {
            guard let a = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)),
                  let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)) else { throw WavezError.exportFailed }
            src.framePosition = aStart; try src.read(into: a, frameCount: AVAudioFrameCount(frames))
            src.framePosition = bStart; try src.read(into: b, frameCount: AVAudioFrameCount(frames))
            let n = Int(min(a.frameLength, b.frameLength))
            guard n > 0, let da = a.floatChannelData, let db = b.floatChannelData else { return }
            for i in 0..<n {
                let x = Float(i) / Float(max(n - 1, 1)) * .pi / 2
                let ga = cos(x), gb = sin(x)
                for c in 0..<channels { da[c][i] = da[c][i] * ga + db[c][i] * gb }
            }
            a.frameLength = AVAudioFrameCount(n)
            try dst.write(from: a)
        }

        for idx in 0..<spans.count {
            let sp = spans[idx]
            let inCross = idx > 0 ? cross[idx - 1] : 0
            let outCross = idx < spans.count - 1 ? cross[idx] : 0
            try writeBody(sp.first + inCross, sp.last - outCross,
                          fadeIn: idx > 0 && inCross == 0, fadeOut: idx < spans.count - 1 && outCross == 0)
            if outCross > 0 { try writeCrossfade(aStart: sp.last - outCross, bStart: spans[idx + 1].first, frames: Int(outCross)) }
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

/// Operaciones sobre tramos de tiempo (segundos).
enum RangeMath {
    typealias Span = (start: Double, end: Double)

    /// Ordena y une tramos que se solapan o se tocan.
    static func merged(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for s in spans.filter({ $0.end > $0.start }).sorted(by: { $0.start < $1.start }) {
            if let last = out.last, s.start <= last.end + 0.001 { out[out.count - 1].end = max(last.end, s.end) }
            else { out.append(s) }
        }
        return out
    }

    /// Lo que queda de [0, duration] al quitar `removed` (que debe venir unido y ordenado).
    static func complement(of removed: [Span], duration: Double) -> [Span] {
        var out: [Span] = []
        var cursor = 0.0
        for r in removed {
            if r.start - cursor > 0.001 { out.append((cursor, r.start)) }
            cursor = max(cursor, r.end)
        }
        if duration - cursor > 0.001 { out.append((cursor, duration)) }
        return out
    }
}
