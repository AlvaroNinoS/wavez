import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorModel: ObservableObject {
    enum Status: Equatable { case idle, working, done(URL), failed }

    let url: URL
    @Published var peaks: [Float] = []
    @Published var duration: Double = 0
    @Published var start: Double = 0
    @Published var end: Double = 0
    @Published var playhead: Double = 0
    @Published var playing = false
    @Published var format: ExportFormat = .m4a
    @Published var status: Status = .idle
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private let minLength = 0.1

    init(url: URL) {
        self.url = url
        Task.detached { [url] in
            let r = try? AudioExporter.peaks(url: url, buckets: 600)
            await MainActor.run { [weak self] in
                guard let self, let r else { return }
                self.peaks = r.peaks; self.duration = r.duration; self.end = r.duration
            }
        }
    }

    var isCropped: Bool { start > 0.01 || end < duration - 0.01 }
    func setStart(_ t: Double) { start = max(0, min(t, end - minLength)); playhead = max(playhead, start) }
    func setEnd(_ t: Double) { end = min(duration, max(t, start + minLength)); playhead = min(playhead, end) }
    func reset() { start = 0; end = duration; playhead = 0; status = .idle }

    func togglePlay() {
        if playing { stopPlayback(); return }
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p
        p.currentTime = (playhead >= start && playhead < end - 0.05) ? playhead : start
        p.play(); playing = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.playhead = p.currentTime
                if p.currentTime >= self.end || !p.isPlaying { self.stopPlayback(); self.playhead = self.start }
            }
        }
    }

    func stopPlayback() { timer?.invalidate(); timer = nil; player?.stop(); player = nil; playing = false }

    func export(into folder: URL) async -> URL? {
        stopPlayback()
        status = .working
        let base = url.deletingPathExtension().lastPathComponent + (isCropped ? " " + String(localized: "(crop)") : "")
        let dest = AudioExporter.uniqueURL(in: folder, base: base, ext: format.ext)
        let (src, s, e, f) = (url, start, end, format)
        let ok = await Task.detached { (try? AudioExporter.export(source: src, start: s, end: e, format: f, to: dest)) != nil }.value
        if ok { status = .done(dest); return dest }
        try? FileManager.default.removeItem(at: dest)
        status = .failed; return nil
    }
}

// MARK: - Editor tab

struct EditorTab: View {
    @EnvironmentObject var rec: Recorder

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            fileList.frame(width: 230)
            Group {
                if let r = rec.editing { EditorPane(recording: r).id(r.url) }
                else {
                    VStack(spacing: 8) {
                        Image(systemName: "scissors").font(.system(size: 32)).foregroundStyle(.white.opacity(0.25))
                        Text("Choose a recording to edit").font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(RoundedRectangle(cornerRadius: 22).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.08)))
        }
    }

    var fileList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("FILES").font(.system(size: 11, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.4))
                Spacer()
                Button { rec.openFile() } label: { Label("Open…", systemImage: "plus") }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.cyan)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(rec.recordings) { r in
                        let sel = rec.editing?.url == r.url
                        Button { rec.editing = r } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                                Text("\(timeString(r.duration)) · \(r.url.pathExtension.uppercased())").font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.45))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(RoundedRectangle(cornerRadius: 12).fill(sel ? Theme.violet.opacity(0.3) : Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(sel ? Theme.violet : .clear, lineWidth: 1.2))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct EditorPane: View {
    @EnvironmentObject var rec: Recorder
    @EnvironmentObject var player: Player
    let recording: Recording
    @StateObject private var m: EditorModel

    init(recording: Recording) {
        self.recording = recording
        _m = StateObject(wrappedValue: EditorModel(url: recording.url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(recording.url.lastPathComponent).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            TrimWaveform(m: m).frame(height: 160)
            HStack(spacing: 22) {
                Button { m.togglePlay() } label: {
                    Image(systemName: m.playing ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .bold))
                        .frame(width: 44, height: 44).background(Circle().fill(Theme.brand)).foregroundStyle(.white)
                }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                stat("START", m.start); stat("END", m.end); stat("DURATION", m.end - m.start)
                Spacer()
                Button("Reset") { m.reset() }.buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(m.isCropped ? 0.7 : 0.25)).disabled(!m.isCropped)
            }
            Divider().overlay(Color.white.opacity(0.08))
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FORMAT").font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.4))
                    Picker("", selection: $m.format) { ForEach(ExportFormat.allCases) { Text($0.label).tag($0) } }
                        .labelsHidden().pickerStyle(.menu).frame(width: 210)
                    Text(m.format.hint).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                Spacer()
                statusView
                Button { Task { if await m.export(into: Recorder.folder) != nil { await rec.loadRecordings() } } } label: {
                    Label(m.isCropped ? LocalizedStringKey("Export crop") : LocalizedStringKey("Export"), systemImage: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Capsule().fill(Theme.brand)).foregroundStyle(.white)
                }.buttonStyle(.plain).disabled(m.status == .working || m.duration == 0)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .onAppear { player.stop() }
        .onDisappear { m.stopPlayback() }
    }

    @ViewBuilder var statusView: some View {
        switch m.status {
        case .working: ProgressView().controlSize(.small)
        case .done(let u):
            Button { NSWorkspace.shared.activateFileViewerSelecting([u]) } label: { Label("Saved · Show", systemImage: "checkmark.circle.fill") }
                .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
        case .failed: Label("Export failed", systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.orange)
        case .idle: EmptyView()
        }
    }

    func stat(_ title: LocalizedStringKey, _ t: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.4))
            Text(preciseTime(t)).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(.white)
        }
    }
}

func preciseTime(_ t: Double) -> String {
    let m = Int(t) / 60, s = t - Double(m * 60)
    return String(format: "%02d:%04.1f", m, s)
}

struct TrimWaveform: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, d = max(m.duration, 0.001)
            let x0 = w * m.start / d, x1 = w * m.end / d
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    let n = max(m.peaks.count, 1), step = size.width / CGFloat(n), mid = size.height / 2
                    let grad = GraphicsContext.Shading.linearGradient(Gradient(colors: [Theme.violet, Theme.pink, Theme.orange]),
                                                                      startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
                    for (i, p) in m.peaks.enumerated() {
                        let x = CGFloat(i) * step, bh = max(2, CGFloat(p) * mid * 0.95)
                        let r = Path(roundedRect: CGRect(x: x + step * 0.15, y: mid - bh, width: step * 0.7, height: bh * 2), cornerRadius: 1.5)
                        let inside = x + step / 2 >= x0 && x + step / 2 <= x1
                        ctx.fill(r, with: inside ? grad : .color(.white.opacity(0.16)))
                    }
                }
                Rectangle().fill(.white).frame(width: 2, height: h)
                    .offset(x: w * m.playhead / d - 1).opacity(m.playing || m.playhead > m.start ? 0.9 : 0)
                handle(at: x0, height: h, leading: true)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave")).onChanged { m.setStart(Double($0.location.x / w) * d) })
                handle(at: x1, height: h, leading: false)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave")).onChanged { m.setEnd(Double($0.location.x / w) * d) })
            }
            .coordinateSpace(name: "wave")
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    func handle(at x: CGFloat, height: CGFloat, leading: Bool) -> some View {
        ZStack {
            Rectangle().fill(Color.clear).frame(width: 22, height: height).contentShape(Rectangle())
            Capsule().fill(Theme.cyan).frame(width: 4, height: height)
            Capsule().fill(Theme.cyan).frame(width: 12, height: 30).overlay(Capsule().fill(.black.opacity(0.5)).frame(width: 2, height: 14))
        }
        .offset(x: x - 11)
        .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
    }
}
