import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum EditMode: String, CaseIterable { case keep, remove }
enum SnapMode: String, CaseIterable { case off, beat, bar }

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
    @Published var mode: EditMode = .keep
    @Published var tempo: TempoInfo?
    @Published var analyzing = true
    @Published var snap: SnapMode = .beat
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
        Task.detached { [url] in
            let t = try? TempoDetector.analyze(url: url)
            await MainActor.run { [weak self] in self?.tempo = t; self?.analyzing = false }
        }
    }

    // MARK: selección

    /// Duración del audio resultante.
    var resultDuration: Double { mode == .keep ? end - start : duration - (end - start) }
    /// Hay algún cambio respecto al archivo original.
    var isModified: Bool { mode == .remove || start > 0.01 || end < duration - 0.01 }
    var canExport: Bool { duration > 0 && resultDuration >= minLength && status != .working }

    /// Acerca `t` al pulso (o compás) más cercano; los extremos del archivo también cuentan.
    func snapped(_ t: Double) -> Double {
        guard snap != .off, let tempo else { return t }
        let step = tempo.period * (snap == .bar ? 4 : 1)
        let grid = tempo.offset + ((t - tempo.offset) / step).rounded() * step
        return [grid, 0, duration].min { abs($0 - t) < abs($1 - t) } ?? t
    }

    func setStart(_ t: Double) { start = max(0, min(snapped(t), end - minLength)); playhead = max(playhead, start) }
    func setEnd(_ t: Double) { end = min(duration, max(snapped(t), start + minLength)); playhead = min(playhead, end) }
    func reset() { stopPlayback(); mode = .keep; start = 0; end = duration; playhead = 0; status = .idle }

    func setMode(_ m: EditMode) {
        guard m != mode else { return }
        stopPlayback()
        mode = m
        // Quitar todo el archivo no tiene sentido: propone un fragmento central.
        if m == .remove, start <= 0.01, end >= duration - 0.01 {
            start = snapped(duration * 0.4); end = max(start + minLength, snapped(duration * 0.6))
        }
        status = .idle
    }

    /// Mueve la posición de reproducción. En modo «conservar» se queda dentro de la selección.
    func seek(_ t: Double) {
        let lo = mode == .keep ? start : 0, hi = mode == .keep ? end : duration
        playhead = min(max(t, lo), hi)
        player?.currentTime = playhead
    }

    func scaleTempo(_ factor: Double) { tempo?.scale(by: factor) }

    // MARK: reproducción

    func togglePlay() {
        if playing { stopPlayback(); return }
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p
        switch mode {
        case .keep:
            p.currentTime = (playhead >= start && playhead < end - 0.05) ? playhead : start
        case .remove:
            // Empieza 2 s antes del corte para oír cómo queda la unión.
            let inCut = playhead >= start && playhead < end
            p.currentTime = (playhead > 0 && playhead < duration - 0.05 && !inCut) ? playhead : max(0, start - 2)
        }
        p.play(); playing = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let p = player else { return }
        let t = p.currentTime
        playhead = t
        switch mode {
        case .keep:
            if t >= end || !p.isPlaying { stopPlayback(); playhead = start }
        case .remove:
            if t >= start && t < end { p.currentTime = end }
            if !p.isPlaying { stopPlayback(); playhead = start }
        }
    }

    func stopPlayback() { timer?.invalidate(); timer = nil; player?.stop(); player = nil; playing = false }

    // MARK: exportación

    func export(into folder: URL) async -> URL? {
        stopPlayback()
        status = .working
        let suffix: String
        switch mode {
        case .keep: suffix = isModified ? " " + String(localized: "(crop)") : ""
        case .remove: suffix = " " + String(localized: "(cut)")
        }
        let dest = AudioExporter.uniqueURL(in: folder, base: url.deletingPathExtension().lastPathComponent + suffix, ext: format.ext)
        let ranges: [ClosedRange<Double>] = mode == .keep ? [start...end] : [0...start, end...duration]
        let (src, f) = (url, format)
        let ok = await Task.detached { (try? AudioExporter.export(source: src, ranges: ranges, format: f, to: dest)) != nil }.value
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
            Picker("", selection: Binding(get: { m.mode }, set: { m.setMode($0) })) {
                Text("Keep selection").tag(EditMode.keep)
                Text("Remove selection").tag(EditMode.remove)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            TrimWaveform(m: m).frame(height: 160)
            HStack(spacing: 22) {
                Button { m.togglePlay() } label: {
                    Image(systemName: m.playing ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .bold))
                        .frame(width: 44, height: 44).background(Circle().fill(Theme.brand)).foregroundStyle(.white)
                }.buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                stat("START", m.start); stat("END", m.end); stat("DURATION", m.resultDuration)
                Spacer()
                Button("Reset") { m.reset() }.buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(m.isModified ? 0.7 : 0.25)).disabled(!m.isModified)
            }
            tempoRow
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
                    Label(exportTitle, systemImage: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Capsule().fill(Theme.brand)).foregroundStyle(.white)
                }.buttonStyle(.plain).disabled(!m.canExport).opacity(m.canExport ? 1 : 0.4)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .onAppear { player.stop() }
        .onDisappear { m.stopPlayback() }
    }

    var exportTitle: LocalizedStringKey {
        switch m.mode {
        case .remove: "Export cut"
        case .keep: m.isModified ? "Export crop" : "Export"
        }
    }

    var tempoRow: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 4) {
                Text("TEMPO").font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.4))
                if m.analyzing {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Detecting tempo…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)) }
                } else if let t = m.tempo {
                    HStack(spacing: 8) {
                        Text(String(format: "%.1f", t.bpm)).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(.white)
                        Text("BPM").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                        chip("½", help: "Half tempo") { m.scaleTempo(0.5) }
                        chip("×2", help: "Double tempo") { m.scaleTempo(2) }
                    }
                } else {
                    Text("Tempo not detected").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("SNAP TO").font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.4))
                Picker("", selection: $m.snap) {
                    Text("Off").tag(SnapMode.off)
                    Text("Beat").tag(SnapMode.beat)
                    Text("Bar").tag(SnapMode.bar)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().disabled(m.tempo == nil)
            }
            Spacer()
        }
    }

    func chip(_ label: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Color.white.opacity(0.12)))
        }.buttonStyle(.plain).help(help)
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
                        let inSel = x + step / 2 >= x0 && x + step / 2 <= x1
                        switch m.mode {
                        case .keep: ctx.fill(r, with: inSel ? grad : .color(.white.opacity(0.16)))
                        case .remove: ctx.fill(r, with: inSel ? .color(Theme.pink.opacity(0.28)) : grad)
                        }
                    }
                    // Rejilla: pulsos y compases; si los pulsos quedan muy juntos, solo compases.
                    if let t = m.tempo, m.duration > 0 {
                        let pps = size.width / m.duration
                        let beatsVisible = t.period * pps >= 7
                        if beatsVisible || t.period * 4 * pps >= 7 {
                            var time = t.offset, k = 0
                            while time < m.duration {
                                let isBar = k % 4 == 0
                                if beatsVisible || isBar {
                                    let line = Path(CGRect(x: time * pps - 0.5, y: 0, width: 1, height: size.height))
                                    ctx.fill(line, with: .color(.white.opacity(isBar ? 0.22 : 0.08)))
                                }
                                time += t.period; k += 1
                            }
                        }
                    }
                }
                // Capa para mover la posición de reproducción haciendo clic o arrastrando sobre la onda.
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
                        .onChanged { m.seek(Double($0.location.x / w) * d) })
                if m.playing || m.playhead > 0.001 {
                    let x = w * m.playhead / d
                    Rectangle().fill(.white).frame(width: 2, height: h).offset(x: x - 1).opacity(0.9).allowsHitTesting(false)
                    Text(preciseTime(m.playhead))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .offset(x: min(max(x - 24, 2), w - 52), y: 4).allowsHitTesting(false)
                }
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
