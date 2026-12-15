import Accelerate
import AVFoundation

/// Busca, por similitud musical (armonía y nivel), el mejor punto donde reanudar el audio tras un corte.
final class JoinAligner: @unchecked Sendable {
    private let hop: Double            // segundos entre fotogramas
    private let frames: Int
    private let cumChroma: [Float]     // sumas acumuladas, 12 valores por fotograma
    private let cumEnergy: [Float]     // sumas acumuladas del nivel en dB

    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let sr = file.processingFormat.sampleRate
        let n = 8192, hopN = 2048, log2n: vDSP_Length = 13
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)),
              let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32_768) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        // Cada banda de la FFT cuenta para una de las 12 notas (entre 60 Hz y 4 kHz).
        let pitchClass: [Int] = (0..<n / 2).map { k in
            let f = Double(k) * sr / Double(n)
            guard f >= 60, f <= 4000 else { return -1 }
            return ((Int((12 * log2(f / 440) + 69).rounded()) % 12) + 12) % 12
        }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var real = [Float](repeating: 0, count: n / 2), imag = real, mags = real
        var frame = [Float](repeating: 0, count: n)

        var pending: [Float] = []
        var cc: [Float] = [Float](repeating: 0, count: 12), ce: Float = 0
        var cumC: [Float] = cc, cumE: [Float] = [0]
        let channels = Int(file.processingFormat.channelCount)

        while file.framePosition < file.length {
            guard (try? file.read(into: chunk, frameCount: 32_768)) != nil, chunk.frameLength > 0, let data = chunk.floatChannelData else { break }
            for i in 0..<Int(chunk.frameLength) {
                var v: Float = 0
                for c in 0..<channels { v += data[c][i] }
                pending.append(v / Float(channels))
            }
            while pending.count >= n {
                var sumSq: Float = 0
                for i in 0..<n { let x = pending[i]; sumSq += x * x; frame[i] = x * window[i] }
                real.withUnsafeMutableBufferPointer { rp in
                    imag.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
                    }
                }
                var chroma = [Float](repeating: 0, count: 12)
                for k in 1..<n / 2 where pitchClass[k] >= 0 { chroma[pitchClass[k]] += sqrt(mags[k]) }
                let norm = max(sqrt(chroma.reduce(0) { $0 + $1 * $1 }), 1e-9)
                for i in 0..<12 { cc[i] = chroma[i] / norm; cumC.append(cumC[cumC.count - 12 + i] + cc[i]) }
                ce = 20 * log10(max(sqrt(sumSq / Float(n)), 1e-5))
                cumE.append(cumE[cumE.count - 1] + ce)
                pending.removeFirst(hopN)
            }
        }
        frames = cumE.count - 1
        guard frames > 8 else { return nil }
        hop = Double(hopN) / sr
        cumChroma = cumC
        cumEnergy = cumE
    }

    /// Media de armonía y nivel entre t0 y t1 (segundos).
    private func mean(_ t0: Double, _ t1: Double) -> (chroma: [Float], energy: Float) {
        let a = min(max(0, Int(t0 / hop)), frames - 1)
        let b = min(max(a + 1, Int(t1 / hop)), frames)
        let count = Float(b - a)
        var c = [Float](repeating: 0, count: 12)
        for i in 0..<12 { c[i] = (cumChroma[b * 12 + i] - cumChroma[a * 12 + i]) / count }
        return (c, (cumEnergy[b] - cumEnergy[a]) / count)
    }

    /// Distancia entre dos fragmentos: correlación centrada de la armonía (0 = idéntica) más la diferencia de nivel.
    private func distance(_ x: (chroma: [Float], energy: Float), _ y: (chroma: [Float], energy: Float)) -> Float {
        let mx = x.chroma.reduce(0, +) / 12, my = y.chroma.reduce(0, +) / 12
        var dot: Float = 0, nx: Float = 0, ny: Float = 0
        for i in 0..<12 {
            let a = x.chroma[i] - mx, b = y.chroma[i] - my
            dot += a * b; nx += a * a; ny += b * b
        }
        let corr = dot / max(sqrt(nx * ny), 1e-9)
        return (1 - corr) + 0.04 * abs(x.energy - y.energy)
    }

    /// Para un corte que quita [start, end], devuelve el mejor punto donde reanudar (end + k pulsos).
    /// Compara cómo suena antes y después del inicio del corte con cómo sonaría antes y después del nuevo punto.
    /// Es un ajuste fino: como máximo `maxBeats` pulsos, y sin dejar el corte por debajo de la mitad de lo pedido.
    func bestResume(cutStart s: Double, cutEnd e: Double, period p: Double, duration d: Double, maxBeats: Int = 8) -> (end: Double, improved: Bool) {
        let w = min(max(2 * p, 0.5), 3)
        func score(_ end: Double, _ k: Int) -> Float {
            distance(mean(s - w, s), mean(end - w, end)) + distance(mean(s, s + w), mean(end, end + w)) + 0.01 * Float(abs(k))
        }
        let base = score(e, 0)
        var best = (end: e, score: base)
        for k in -maxBeats...maxBeats where k != 0 {
            let end = e + Double(k) * p
            guard end - s >= max(0.5, p, 0.5 * (e - s)), end <= d - 0.1, end - w >= 0 else { continue }
            let sc = score(end, k)
            if sc < best.score { best = (end, sc) }
        }
        // Solo se mueve si la nueva unión es claramente mejor y además buena en sí misma.
        return (best.score < base - 0.02 && best.score < 0.5) ? (best.end, true) : (e, false)
    }
}
