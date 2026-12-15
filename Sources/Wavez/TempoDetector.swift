import AVFoundation

struct TempoInfo: Equatable {
    var bpm: Double
    /// Posición (s) del primer pulso, siempre dentro de [0, period).
    var offset: Double

    var period: Double { 60 / bpm }

    mutating func scale(by factor: Double) {
        bpm *= factor
        offset = offset.truncatingRemainder(dividingBy: period)
    }
}

/// Estima el tempo y la fase de los pulsos a partir de la envolvente de energía del audio.
enum TempoDetector {
    private static let fps = 100.0   // fotogramas de la envolvente por segundo

    static func analyze(url: URL, maxSeconds: Double = 360) throws -> TempoInfo? {
        let onset = try onsetEnvelope(url: url, maxSeconds: maxSeconds)
        guard onset.count > Int(fps * 4), (onset.max() ?? 0) > 0 else { return nil }
        return search(onset)
    }

    // MARK: envolvente de onsets

    private static func onsetEnvelope(url: URL, maxSeconds: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let sr = file.processingFormat.sampleRate
        let hop = max(1, Int((sr / fps).rounded()))
        let limit = min(file.length, AVAudioFramePosition(maxSeconds * sr))
        let chunk = AVAudioFrameCount(hop * 100)
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return [] }
        let channels = Int(file.processingFormat.channelCount)
        var level: [Float] = []
        var pos: AVAudioFramePosition = 0
        while pos < limit {
            try file.read(into: buf, frameCount: chunk)
            let n = Int(buf.frameLength)
            if n == 0 { break }
            guard let data = buf.floatChannelData else { break }
            for j in 0..<(n / hop) {
                var sum: Float = 0
                for c in 0..<channels { for i in (j * hop)..<((j + 1) * hop) { let v = data[c][i]; sum += v * v } }
                level.append(log10(1 + 100 * sqrt(sum / Float(hop * channels))))
            }
            pos += Int64(n)
        }
        // Flujo positivo respecto a la media local reciente, suavizado con 3 puntos.
        var onset = [Float](repeating: 0, count: level.count)
        let w = 8
        for i in w..<max(w, level.count) {
            var mean: Float = 0
            for k in 1...w { mean += level[i - k] }
            onset[i] = max(0, level[i] - mean / Float(w))
        }
        var smooth = onset
        for i in 1..<max(1, onset.count - 1) { smooth[i] = 0.25 * onset[i - 1] + 0.5 * onset[i] + 0.25 * onset[i + 1] }
        return smooth
    }

    // MARK: búsqueda de tempo y fase

    /// Media de la envolvente en las posiciones de una rejilla de pulsos.
    private static func score(_ o: [Float], bpm: Double, phase: Double) -> Float {
        let period = 60 * fps / bpm
        var sum: Float = 0, n = 0
        var t = phase
        while t < Double(o.count - 1) {
            let i = Int(t), f = Float(t - Double(i))
            sum += o[i] * (1 - f) + o[i + 1] * f
            n += 1
            t += period
        }
        return n > 0 ? sum / Float(n) : 0
    }

    private static func search(_ o: [Float]) -> TempoInfo? {
        // Preferencia suave por tempos habituales (resuelve la ambigüedad de octavas).
        func prior(_ bpm: Double) -> Float { Float(exp(-0.5 * pow(log2(bpm / 120) / 0.75, 2))) }

        var best = (bpm: 0.0, phase: 0.0, score: Float(0))
        var bpm = 60.0
        while bpm <= 200 {
            let period = 60 * fps / bpm
            var phase = 0.0
            while phase < period {
                let s = score(o, bpm: bpm, phase: phase) * prior(bpm)
                if s > best.score { best = (bpm, phase, s) }
                phase += 1
            }
            bpm += 0.5
        }
        guard best.score > 0 else { return nil }

        // Refinado: tempo con paso fino y fase con medio fotograma de precisión.
        var fine = best
        var b = best.bpm - 0.6
        while b <= best.bpm + 0.6 {
            let period = 60 * fps / b
            var p = best.phase - 2
            while p <= best.phase + 2 {
                let phase = (p + period).truncatingRemainder(dividingBy: period)
                let s = score(o, bpm: b, phase: phase) * prior(b)
                if s > fine.score { fine = (b, phase, s) }
                p += 0.25
            }
            b += 0.05
        }
        var info = TempoInfo(bpm: fine.bpm, offset: fine.phase / fps)
        info.offset = info.offset.truncatingRemainder(dividingBy: info.period)
        return info
    }
}
