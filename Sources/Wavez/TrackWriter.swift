import AVFoundation

/// Escribe buffers de audio en tiempo real a un archivo m4a (AAC).
final class TrackWriter {
    let url: URL
    private(set) var startPTS: CMTime?
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "wavez.trackwriter")

    init(url: URL) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000,
        ])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        writer.startWriting()
    }

    func append(_ sb: CMSampleBuffer) {
        queue.async { [self] in
            guard writer.status == .writing else { return }
            if startPTS == nil {
                startPTS = sb.presentationTimeStamp
                writer.startSession(atSourceTime: sb.presentationTimeStamp)
            }
            if input.isReadyForMoreMediaData { input.append(sb) }
        }
    }

    /// Cierra el archivo. Devuelve nil si no llegó ningún audio.
    func finish() async -> TrackWriter? {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                guard startPTS != nil, writer.status == .writing else {
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: url)
                    cont.resume(returning: nil)
                    return
                }
                input.markAsFinished()
                writer.finishWriting {
                    cont.resume(returning: self.writer.status == .completed ? self : nil)
                }
            }
        }
    }
}

/// Nivel RMS normalizado (0...1, escala dB) de un buffer de audio.
func audioLevel(_ sb: CMSampleBuffer) -> Float {
    guard let fd = CMSampleBufferGetFormatDescription(sb),
          let fmt = AVAudioFormat(cmAudioFormatDescription: fd) as AVAudioFormat?,
          CMSampleBufferGetNumSamples(sb) > 0,
          let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(CMSampleBufferGetNumSamples(sb)))
    else { return 0 }
    let n = Int32(CMSampleBufferGetNumSamples(sb))
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sb, at: 0, frameCount: n, into: pcm.mutableAudioBufferList) == noErr else { return 0 }
    pcm.frameLength = AVAudioFrameCount(n)
    let frames = Int(pcm.frameLength)
    let channels = Int(fmt.channelCount)
    var sum: Float = 0
    if let f = pcm.floatChannelData {
        for c in 0..<channels { for i in 0..<frames { let v = f[c][i]; sum += v * v } }
    } else if let s = pcm.int16ChannelData {
        for c in 0..<channels { for i in 0..<frames { let v = Float(s[c][i]) / 32768; sum += v * v } }
    } else { return 0 }
    let rms = sqrt(sum / Float(max(frames * channels, 1)))
    let db = 20 * log10(max(rms, 0.000_01))
    return max(0, min(1, (db + 60) / 60))
}
