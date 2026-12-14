import AVFoundation
import AppKit
import SwiftUI

struct AudioApp: Identifiable, Hashable {
    let id: String   // bundle id
    let name: String
}

struct Recording: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let date: Date
    let duration: Double
}

private final class Levels {
    private let lock = NSLock()
    private var s: Float = 0, m: Float = 0
    func set(system v: Float? = nil, mic w: Float? = nil) {
        lock.lock(); if let v { s = max(s, v) }; if let w { m = max(m, w) }; lock.unlock()
    }
    /// Devuelve el pico acumulado y lo reinicia.
    func take() -> (Float, Float) { lock.lock(); defer { lock.unlock() }; let r = (s, m); s = 0; m = 0; return r }
}

enum AppTab: String, CaseIterable, Identifiable {
    case recorder, editor
    var id: String { rawValue }
    var title: LocalizedStringKey { self == .recorder ? "Recorder" : "Editor" }
    var icon: String { self == .recorder ? "record.circle" : "scissors" }
}

@MainActor
final class Recorder: ObservableObject {
    enum Phase { case idle, recording, saving }

    @Published var systemEnabled = true
    @Published var micEnabled = false
    @Published var selectedApp: String? = nil   // nil = todo el sistema
    @Published var apps: [AudioApp] = []
    @Published var mics: [AVCaptureDevice] = []
    @Published var micID: String = ""
    @Published var phase: Phase = .idle
    @Published var elapsed: TimeInterval = 0
    @Published var systemLevel: Float = 0
    @Published var micLevel: Float = 0
    @Published var systemHistory: [Float] = Array(repeating: 0, count: 90)
    @Published var micHistory: [Float] = Array(repeating: 0, count: 90)
    @Published var error: WavezError?
    @Published var recordings: [Recording] = []
    @Published var tab: AppTab = .recorder
    @Published var editing: Recording?

    private let system = SystemCapture()
    private let mic = MicCapture()
    private var sysWriter: TrackWriter?
    private var micWriter: TrackWriter?
    private let levels = Levels()
    private var ticker: Timer?
    private var startedAt = Date()
    private let tmp = FileManager.default.temporaryDirectory

    static let folder: URL = {
        let u = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Wavez")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    init() {
        refreshSources()
        Task { await loadRecordings() }
        for n in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshSources() }
            }
        }
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshSources() }
            }
        }
        system.onAudio = { [levels, weak self] sb in
            levels.set(system: audioLevel(sb)); self?.sysWriter?.append(sb)
        }
        mic.onAudio = { [levels, weak self] sb in
            levels.set(mic: audioLevel(sb)); self?.micWriter?.append(sb)
        }
        system.onStop = { [weak self] _ in Task { @MainActor in if self?.phase == .recording { await self?.stop() } } }
    }

    func refreshSources() {
        mics = MicCapture.devices()
        if !mics.contains(where: { $0.uniqueID == micID }) {
            micID = (AVCaptureDevice.default(for: .audio) ?? mics.first)?.uniqueID ?? ""
        }
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { a in a.bundleIdentifier.flatMap { id in a.localizedName.map { AudioApp(id: id, name: $0) } } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let s = selectedApp, !apps.contains(where: { $0.id == s }) { selectedApp = nil }
    }

    var canRecord: Bool { (systemEnabled || (micEnabled && !micID.isEmpty)) && phase == .idle }

    func toggle() { Task { phase == .recording ? await stop() : await start() } }

    func start() async {
        guard canRecord else { return }
        error = nil
        let useSys = systemEnabled, useMic = micEnabled && !micID.isEmpty
        do {
            if useMic {
                let ok = await AVCaptureDevice.requestAccess(for: .audio)
                guard ok else { throw WavezError.micPermission }
            }
            if useSys, !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
                throw WavezError.screenPermission
            }
            let id = UUID().uuidString
            sysWriter = useSys ? try TrackWriter(url: tmp.appendingPathComponent("wavez-sys-\(id).m4a")) : nil
            micWriter = useMic ? try TrackWriter(url: tmp.appendingPathComponent("wavez-mic-\(id).m4a")) : nil
            if useSys {
                do { try await system.start(appBundleID: selectedApp) }
                catch { throw WavezError.screenPermission }
            }
            if useMic { try mic.start(deviceID: micID) }
        } catch let e as WavezError {
            await teardown(); error = e; return
        } catch {
            await teardown(); self.error = .noMic; return
        }
        startedAt = Date(); elapsed = 0; phase = .recording
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard phase == .recording else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        let (s, m) = levels.take()
        systemLevel = max(s, systemLevel * 0.8); micLevel = max(m, micLevel * 0.8)
        systemHistory.removeFirst(); systemHistory.append(s)
        micHistory.removeFirst(); micHistory.append(m)
    }

    private func teardown() async {
        ticker?.invalidate(); ticker = nil
        await system.stop(); mic.stop()
        let a = await sysWriter?.finish(), b = await micWriter?.finish()
        sysWriter = nil; micWriter = nil
        _ = (a, b)
    }

    func stop() async {
        guard phase == .recording else { return }
        phase = .saving
        ticker?.invalidate(); ticker = nil
        await system.stop(); mic.stop()
        let tracks = [await sysWriter?.finish(), await micWriter?.finish()].compactMap { $0 }
        sysWriter = nil; micWriter = nil
        systemLevel = 0; micLevel = 0
        systemHistory = Array(repeating: 0, count: 90); micHistory = systemHistory
        do {
            guard !tracks.isEmpty else { throw WavezError.nothingRecorded }
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let dest = Recorder.folder.appendingPathComponent("Wavez \(df.string(from: Date())).m4a")
            try await Self.merge(tracks, to: dest)
            tracks.forEach { try? FileManager.default.removeItem(at: $0.url) }
            await loadRecordings()
        } catch let e as WavezError { error = e } catch { self.error = .exportFailed }
        phase = .idle
    }

    /// Mezcla una o dos pistas en un único m4a, alineadas por su timestamp de inicio.
    private static func merge(_ tracks: [TrackWriter], to dest: URL) async throws {
        if tracks.count == 1 { try FileManager.default.moveItem(at: tracks[0].url, to: dest); return }
        let comp = AVMutableComposition()
        let origin = tracks.compactMap(\.startPTS).min() ?? .zero
        var params: [AVMutableAudioMixInputParameters] = []
        for t in tracks {
            let asset = AVURLAsset(url: t.url)
            guard let src = try await asset.loadTracks(withMediaType: .audio).first,
                  let dst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw WavezError.exportFailed }
            let dur = try await asset.load(.duration)
            try dst.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: src, at: (t.startPTS ?? origin) - origin)
            params.append(AVMutableAudioMixInputParameters(track: dst))
        }
        let mix = AVMutableAudioMix(); mix.inputParameters = params
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else { throw WavezError.exportFailed }
        export.audioMix = mix
        if #available(macOS 15, *) {
            try await export.export(to: dest, as: .m4a)
        } else {
            export.outputURL = dest
            export.outputFileType = .m4a
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in export.exportAsynchronously { c.resume() } }
            guard export.status == .completed else { throw WavezError.exportFailed }
        }
    }

    func loadRecordings() async {
        let urls = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.creationDateKey]))?
            .filter { ["m4a", "wav", "aiff", "flac"].contains($0.pathExtension.lowercased()) } ?? []
        var list: [Recording] = []
        for u in urls {
            let d = (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0
            let date = (try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            list.append(Recording(url: u, date: date, duration: d))
        }
        recordings = list.sorted { $0.date > $1.date }
    }

    func edit(_ r: Recording) { editing = r; tab = .editor }

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let u = panel.url else { return }
        Task {
            let d = (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0
            editing = Recording(url: u, date: Date(), duration: d)
        }
    }

    func trash(_ r: Recording) {
        if editing?.url == r.url { editing = nil }
        try? FileManager.default.trashItem(at: r.url, resultingItemURL: nil)
        recordings.removeAll { $0 == r }
    }
}

@MainActor
final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var current: URL?
    @Published var progress: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func toggle(_ url: URL) {
        if current == url { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.delegate = self; p.play(); player = p; current = url
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.progress = p.duration > 0 ? p.currentTime / p.duration : 0
            }
        }
    }

    func stop() { timer?.invalidate(); player?.stop(); player = nil; current = nil; progress = 0 }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}
