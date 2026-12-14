import AVFoundation
import ScreenCaptureKit

/// Audio interno del Mac (todo el sistema o una sola app) vía ScreenCaptureKit.
final class SystemCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "wavez.system")
    var onAudio: ((CMSampleBuffer) -> Void)?
    var onStop: ((Error) -> Void)?

    func start(appBundleID: String?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw WavezError.noDisplay }
        let filter: SCContentFilter
        if let id = appBundleID, let app = content.applications.first(where: { $0.bundleIdentifier == id }) {
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) // ignorado; evita avisos de SCK
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid, CMSampleBufferGetNumSamples(sb) > 0 else { return }
        onAudio?(sb)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { onStop?(error) }
}

/// Micrófono o dispositivo externo de entrada (AVCaptureSession).
final class MicCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "wavez.mic")
    var onAudio: ((CMSampleBuffer) -> Void)?

    func start(deviceID: String) throws {
        guard let dev = AVCaptureDevice(uniqueID: deviceID) else { throw WavezError.noMic }
        let input = try AVCaptureDeviceInput(device: dev)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration(); throw WavezError.noMic
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
    }

    func stop() { session.stopRunning() }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sb.isValid, CMSampleBufferGetNumSamples(sb) > 0 else { return }
        onAudio?(sb)
    }

    static func devices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14, *) { types = [.microphone, .external] } else { types = [.builtInMicrophone, .externalUnknown] }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .audio, position: .unspecified).devices
    }
}

enum WavezError: LocalizedError {
    case noDisplay, noMic, screenPermission, micPermission, nothingRecorded, exportFailed
    var errorDescription: String? {
        switch self {
        case .noDisplay: String(localized: "No display found to capture system audio.")
        case .noMic: String(localized: "Could not open the selected input device.")
        case .screenPermission: String(localized: "Wavez needs “Screen & System Audio Recording” permission to capture internal audio.")
        case .micPermission: String(localized: "Wavez needs microphone permission to record external audio.")
        case .nothingRecorded: String(localized: "No audio was received. Make sure something is playing and try again.")
        case .exportFailed: String(localized: "The recording could not be saved.")
        }
    }
}
