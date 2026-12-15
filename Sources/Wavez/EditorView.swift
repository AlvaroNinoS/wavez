import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum EditMode: String, CaseIterable { case keep, remove }

/// Cómo se unen los tramos: fundido cruzado de 0, un pulso, un compás o una duración manual.
enum JoinMode: String, CaseIterable { case off, beat, bar, custom }

enum AlignNote: Equatable { case none, working, failed, done(adjusted: Int, total: Int) }

/// Un tramo ya fijado además de la selección activa (los tiradores).
struct Cut: Identifiable, Equatable {
    let id = UUID()
    var start: Double
    var end: Double
}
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
    @Published var cuts: [Cut] = []
    @Published var join: JoinMode = .beat
    @Published var customJoin: Double = 0.3
    @Published var alignNote: AlignNote = .none
    @Published var canUndoAlign = false
    @Published var previewing = false
    @Published var previewBusy = false
    private var aligner: JoinAligner?
    private var alignSnapshot: (cuts: [Cut], start: Double, end: Double)?
    private var previewPlayer: AVAudioPlayer?
    private var previewTimer: Timer?
    private var previewFile: URL?
    private var previewWindows: [(Double, Double)] = []
    private var previewIndex = 0
    @Published var tempo: TempoInfo?
    @Published var analyzing = true
    @Published var snap: SnapMode = .beat
    /// Zoom horizontal (1 = canción entera) y segundo en que empieza la parte visible.
    @Published var zoom: Double = 1
    @Published var viewStart: Double = 0
    /// Los actualiza la vista: ancho de la onda en puntos y si el cursor está encima.
    var waveWidth: CGFloat = 1
    var hovering = false
    private var scrollMonitor: Any?
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private let minLength = 0.1

    init(url: URL) {
        self.url = url
        Task.detached { [url] in
            let r = try? AudioExporter.peaks(url: url, perSecond: 100)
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

    /// Tramos seleccionados (los fijados más la selección activa), ordenados y sin solapes.
    var regions: [RangeMath.Span] { RangeMath.merged(cuts.map { ($0.start, $0.end) } + [(start, end)]) }
    /// Los tramos de audio que acaban en el archivo: lo seleccionado o, al quitar, lo que queda.
    var outputRanges: [ClosedRange<Double>] {
        let spans = mode == .keep ? regions : RangeMath.complement(of: regions, duration: duration)
        return spans.map { $0.start...$0.end }
    }
    /// Duración del audio resultante.
    var resultDuration: Double {
        outputRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } - joinLengths.reduce(0, +)
    }
    /// Hay algún cambio respecto al archivo original.
    var isModified: Bool { mode == .remove || !cuts.isEmpty || start > 0.01 || end < duration - 0.01 }
    var canExport: Bool { duration > 0 && resultDuration >= minLength && status != .working }

    func covered(_ t: Double) -> Bool {
        (t >= start && t <= end) || cuts.contains { t >= $0.start && t <= $0.end }
    }

    /// Acerca `t` al pulso (o compás) más cercano; los extremos del archivo también cuentan.
    func snapped(_ t: Double) -> Double {
        guard snap != .off, let tempo else { return t }
        let step = tempo.period * (snap == .bar ? 4 : 1)
        let grid = tempo.offset + ((t - tempo.offset) / step).rounded() * step
        return [grid, 0, duration].min { abs($0 - t) < abs($1 - t) } ?? t
    }

    func setStart(_ t: Double) { start = max(0, min(snapped(t), end - minLength)); playhead = max(playhead, start) }
    func setEnd(_ t: Double) { end = min(duration, max(snapped(t), start + minLength)); playhead = min(playhead, end) }
    func reset() { stopPlayback(); stopPreview(); zoomToAll(); cuts = []; alignSnapshot = nil; canUndoAlign = false; alignNote = .none; mode = .keep; start = 0; end = duration; playhead = 0; status = .idle }

    func setMode(_ m: EditMode) {
        guard m != mode else { return }
        stopPlayback()
        mode = m
        // Quitar todo el archivo no tiene sentido: propone un fragmento central.
        if m == .remove, cuts.isEmpty, start <= 0.01, end >= duration - 0.01 {
            start = snapped(duration * 0.4); end = max(start + minLength, snapped(duration * 0.6))
        }
        status = .idle
    }

    /// Mueve la posición de reproducción a cualquier punto de la canción.
    func seek(_ t: Double) {
        playhead = min(max(t, 0), duration)
        player?.currentTime = playhead
    }

    // MARK: uniones

    /// Duración del fundido cruzado según el modo: un pulso, un compás o los milisegundos elegidos a mano.
    var joinLength: Double {
        let beat = tempo?.period ?? 0.5
        switch join {
        case .off: return 0
        case .beat: return beat
        case .bar: return beat * 4
        case .custom: return customJoin
        }
    }
    /// Con pulso/compás se redondea a pulsos enteros para no descuadrar el ritmo; en manual se respeta lo elegido.
    var joinLengths: [Double] {
        AudioExporter.crossfadeLengths(ranges: outputRanges, maxLength: joinLength,
                                       period: (join == .beat || join == .bar) ? tempo?.period : nil)
    }
    /// Instante (en el audio resultante) de cada unión.
    var outputJoinTimes: [Double] {
        let r = outputRanges, l = joinLengths
        var t = 0.0
        return (0..<max(0, r.count - 1)).map { i in
            t += (r[i].upperBound - r[i].lowerBound) - l[i]
            return t + l[i] / 2
        }
    }

    func setJoinMilliseconds(_ ms: Double) { customJoin = ms / 1000; join = .custom }

    /// Cuánto se desvía (ms) un tramo quitado de un número entero de pulsos; nil si no hay tempo.
    func offBeatMilliseconds(length: Double) -> Int? {
        guard let p = tempo?.period else { return nil }
        let r = length.truncatingRemainder(dividingBy: p)
        return Int((min(r, p - r) * 1000).rounded())
    }

    /// Mueve a mano el punto donde se reanuda el audio tras el corte activo (un pulso por paso).
    func nudgeResume(_ steps: Int) {
        let step = tempo?.period ?? 0.05
        end = min(duration, max(start + minLength, end + Double(steps) * step))
        playhead = min(playhead, end)
        status = .idle
    }

    /// Propone para cada corte el punto de reanudación que mejor empalma (en pulsos enteros). Se puede deshacer.
    func alignJoins() async {
        guard mode == .remove, let t = tempo, alignNote != .working else { return }
        stopPlayback(); stopPreview()
        alignNote = .working
        if aligner == nil { let u = url; aligner = await Task.detached { JoinAligner(url: u) }.value }
        guard let al = aligner else { alignNote = .failed; return }
        let before = (cuts, start, end)
        let d = duration, p = t.period
        var adjusted = 0, total = 0
        func fix(_ s: Double, _ e: Double) -> Double? {
            guard s > 0.05, e < d - 0.05 else { return nil }      // un corte al principio o al final no deja unión
            total += 1
            let r = al.bestResume(cutStart: s, cutEnd: e, period: p, duration: d)
            if r.improved { adjusted += 1; return r.end }
            return e
        }
        for i in cuts.indices { if let e = fix(cuts[i].start, cuts[i].end) { cuts[i].end = e } }
        if let e = fix(start, end) { end = e }
        if adjusted > 0 { alignSnapshot = before; canUndoAlign = true }
        alignNote = .done(adjusted: adjusted, total: total)
        status = .idle
    }

    func undoAlign() {
        guard let snap = alignSnapshot else { return }
        cuts = snap.cuts; start = snap.start; end = snap.end
        alignSnapshot = nil; canUndoAlign = false; alignNote = .none
        status = .idle
    }

    // MARK: preescucha de uniones

    /// Genera el resultado completo en un archivo temporal y reproduce unos segundos alrededor de cada unión.
    func togglePreviewJoins() async {
        if previewing { stopPreview(); return }
        let ranges = outputRanges, joins = joinLengths
        guard ranges.count > 1, !previewBusy else { return }
        stopPlayback()
        previewBusy = true
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wavez-preview-\(UUID().uuidString).wav")
        let src = url
        let ok = await Task.detached { (try? AudioExporter.export(source: src, ranges: ranges, joins: joins, format: .wav, to: tmp)) != nil }.value
        previewBusy = false
        guard ok, let p = try? AVAudioPlayer(contentsOf: tmp) else { try? FileManager.default.removeItem(at: tmp); return }
        previewFile = tmp; previewPlayer = p
        previewWindows = outputJoinTimes.map { (max(0, $0 - 3), min(p.duration, $0 + 3)) }
        previewIndex = 0; previewing = true
        playPreviewWindow()
        previewTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.previewTick() }
        }
    }

    private func playPreviewWindow() {
        guard let p = previewPlayer, previewIndex < previewWindows.count else { stopPreview(); return }
        p.currentTime = previewWindows[previewIndex].0
        p.play()
    }

    private func previewTick() {
        guard let p = previewPlayer, previewIndex < previewWindows.count else { stopPreview(); return }
        if p.currentTime >= previewWindows[previewIndex].1 || !p.isPlaying { previewIndex += 1; playPreviewWindow() }
    }

    func stopPreview() {
        previewTimer?.invalidate(); previewTimer = nil
        previewPlayer?.stop(); previewPlayer = nil
        if let f = previewFile { try? FileManager.default.removeItem(at: f) }
        previewFile = nil; previewing = false
    }

    // MARK: varios cortes

    /// Fija la selección actual como un corte más y deja los tiradores listos para otro tramo.
    func addCut() {
        guard end - start >= minLength else { return }
        cuts.append(Cut(start: start, end: end))
        let len = min(end - start, max(1, duration * 0.08))
        var s = end + 0.5
        if s + len > duration { s = max(0, start - 0.5 - len) }
        let e = min(duration, s + len)
        start = s; end = max(e, s + minLength)
        let ss = snapped(start), se = snapped(end)
        if se - ss >= minLength { start = ss; end = se }
        playhead = start
        status = .idle
    }

    /// Intercambia la selección activa con un corte fijado para poder ajustarlo.
    func activate(_ id: Cut.ID) {
        guard let i = cuts.firstIndex(where: { $0.id == id }) else { return }
        let old = (start, end)
        (start, end) = (cuts[i].start, cuts[i].end)
        cuts[i].start = old.0; cuts[i].end = old.1
        playhead = start
        status = .idle
    }

    func removeCut(_ id: Cut.ID) { cuts.removeAll { $0.id == id }; status = .idle }

    // MARK: zoom y desplazamiento

    static let maxZoom = 200.0
    var viewDur: Double { duration > 0 ? duration / zoom : 1 }

    private func clampView() { viewStart = min(max(0, viewStart), max(0, duration - viewDur)) }

    func x(_ t: Double, width: CGFloat) -> CGFloat { CGFloat((t - viewStart) / viewDur) * width }
    func time(atX x: CGFloat, width: CGFloat) -> Double { viewStart + Double(x / max(width, 1)) * viewDur }

    /// Cambia el zoom manteniendo `anchor` (segundos) en la misma posición de la pantalla.
    func setZoom(_ z: Double, anchor: Double? = nil) {
        guard duration > 0 else { return }
        let a = anchor ?? (viewStart + viewDur / 2)
        let rel = (a - viewStart) / viewDur
        zoom = min(max(z, 1), min(Self.maxZoom, max(1, duration / 1.5)))
        viewStart = a - rel * viewDur
        clampView()
    }

    func zoomToSelection() {
        guard duration > 0 else { return }
        let span = max(end - start, 1) * 1.25
        zoom = min(max(duration / span, 1), min(Self.maxZoom, max(1, duration / 1.5)))
        viewStart = (start + end) / 2 - viewDur / 2
        clampView()
    }

    func zoomToAll() { zoom = 1; viewStart = 0 }
    func pan(by seconds: Double) { viewStart += seconds; clampView() }

    /// Si la reproducción sale de la parte visible, pasa la página.
    private func followPlayhead() {
        guard zoom > 1.001, playhead < viewStart || playhead > viewStart + viewDur * 0.97 else { return }
        viewStart = playhead - viewDur * 0.1
        clampView()
    }

    /// Rueda / trackpad horizontal sobre la onda desplazan la vista cuando hay zoom.
    func startScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.hovering, self.zoom > 1.001 else { return event }
            let d = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : event.scrollingDeltaY
            self.pan(by: -Double(d) / Double(max(self.waveWidth, 1)) * self.viewDur)
            return nil
        }
    }

    func stopScrollMonitor() {
        if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        scrollMonitor = nil
    }

    func scaleTempo(_ factor: Double) { tempo?.scale(by: factor) }

    // MARK: reproducción

    /// `t` si cae dentro de lo que sonará; si no, el inicio del siguiente tramo; nil si ya no queda nada.
    private func nextPlayable(_ t: Double) -> Double? {
        for r in outputRanges where t < r.upperBound - 0.001 { return max(t, r.lowerBound) }
        return nil
    }

    func togglePlay() {
        if playing { stopPlayback(); return }
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p
        // Al quitar, empieza 2 s antes del corte para oír cómo queda la unión.
        let from = (mode == .remove && playhead <= 0.001) ? max(0, start - 2) : playhead
        p.currentTime = nextPlayable(from) ?? outputRanges.first?.lowerBound ?? 0
        p.play(); playing = true
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let p = player else { return }
        let t = p.currentTime
        playhead = t
        followPlayhead()
        guard p.isPlaying, let target = nextPlayable(t) else { stopPlayback(); playhead = start; return }
        if target > t + 0.001 { p.currentTime = target; playhead = target }   // salta lo que se quita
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
        let ranges = outputRanges, joins = joinLengths
        let (src, f) = (url, format)
        let ok = await Task.detached { (try? AudioExporter.export(source: src, ranges: ranges, joins: joins, format: f, to: dest)) != nil }.value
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
        ScrollView(.vertical, showsIndicators: false) { content }
            .onAppear { player.stop() }
            .onDisappear { m.stopPlayback(); m.stopPreview() }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(recording.url.lastPathComponent).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            HStack(spacing: 8) {
                Picker("", selection: Binding(get: { m.mode }, set: { m.setMode($0) })) {
                    Text("Keep selection").tag(EditMode.keep)
                    Text("Remove selection").tag(EditMode.remove)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer(minLength: 8)
                zoomControls
            }
            TrimWaveform(m: m)
            cutsRow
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
            joinsSection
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
        }
        .padding(20)
    }

    var cutsRow: some View {
        HStack(spacing: 10) {
            Button { m.addCut() } label: {
                Label(m.mode == .remove ? LocalizedStringKey("Add another cut") : LocalizedStringKey("Add another piece"), systemImage: "plus")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 24).background(Capsule().fill(Color.white.opacity(0.12)))
            }.buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(m.cuts) { c in
                        HStack(spacing: 6) {
                            if m.mode == .remove, let off = m.offBeatMilliseconds(length: c.end - c.start) {
                                Circle().fill(off <= 30 ? Color.green : Theme.orange).frame(width: 7, height: 7)
                                    .help(off <= 30 ? LocalizedStringKey("On the beat") : LocalizedStringKey("Off the beat"))
                            }
                            Button { m.activate(c.id) } label: {
                                Text("\(preciseTime(c.start)) – \(preciseTime(c.end))")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white)
                            }.buttonStyle(.plain).help("Adjust")
                            Button { m.removeCut(c.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.6))
                            }.buttonStyle(.plain).help("Delete")
                        }
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Theme.cyan.opacity(0.18)))
                        .overlay(Capsule().strokeBorder(Theme.cyan.opacity(0.5), lineWidth: 1))
                    }
                }
            }
        }.frame(height: 26)
    }

    var joinsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("CROSSFADE").font(.system(size: 10, weight: .bold)).tracking(1.2).foregroundStyle(.white.opacity(0.4))
                HStack(spacing: 14) {
                    Picker("", selection: $m.join) {
                        Text("Off").tag(JoinMode.off)
                        Text("Beat").tag(JoinMode.beat)
                        Text("Bar").tag(JoinMode.bar)
                        Text("Manual").tag(JoinMode.custom)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Slider(value: Binding(get: { m.joinLength * 1000 }, set: { m.setJoinMilliseconds($0) }), in: 0...4000, step: 10)
                        .frame(width: 130).tint(Theme.pink).help("Crossfade length")
                    Text(String(format: "%d ms", Int((m.joinLength * 1000).rounded())))
                        .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 64, alignment: .leading)
                }
            }
            HStack(spacing: 8) {
                actionChip("wand.and.stars", "Align joins", help: "Moves where each cut resumes, by whole beats, to the point that sounds most like the audio before the cut. You can undo it and adjust by hand.",
                           enabled: m.mode == .remove && m.tempo != nil && m.alignNote != .working) { Task { await m.alignJoins() } }
                if m.canUndoAlign { actionChip("arrow.uturn.backward", "Undo align", help: "Undo align", enabled: true) { m.undoAlign() } }
                actionChip(m.previewing ? "stop.fill" : "ear", m.previewing ? "Stop" : (m.previewBusy ? "Preparing…" : "Hear joins"),
                           help: "Plays a few seconds around each join, with the crossfade applied.",
                           enabled: m.outputRanges.count > 1 && !m.previewBusy) { Task { await m.togglePreviewJoins() } }
                if m.mode == .remove {
                    HStack(spacing: 4) {
                        iconChip("chevron.left", help: "Move the resume point one beat earlier") { m.nudgeResume(-1) }
                        iconChip("chevron.right", help: "Move the resume point one beat later") { m.nudgeResume(1) }
                    }
                }
                alignStatus
                Spacer(minLength: 0)
            }
            if m.mode == .remove, let off = m.offBeatMilliseconds(length: m.end - m.start) {
                HStack(spacing: 6) {
                    Circle().fill(off <= 30 ? Color.green : Theme.orange).frame(width: 7, height: 7)
                    Text(off <= 30 ? LocalizedStringKey("Current cut keeps the beat") : LocalizedStringKey("Current cut is off the beat"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                    if off > 30 { Text(String(format: "(%d ms)", off)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.4)) }
                }
            }
        }
    }

    @ViewBuilder var alignStatus: some View {
        switch m.alignNote {
        case .working: ProgressView().controlSize(.small)
        case .failed: Text("Alignment failed").font(.system(size: 11)).foregroundStyle(Theme.orange)
        case .done(let adjusted, let total):
            Group {
                if total == 0 { Text("No joins to adjust") }
                else if adjusted == 0 { Text("Joins already sound good") }
                else { Text(String(format: String(localized: "%d of %d joins adjusted"), adjusted, total)) }
            }.font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
        case .none: EmptyView()
        }
    }

    func actionChip(_ symbol: String, _ title: LocalizedStringKey, help: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(Color.white.opacity(0.12)))
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.4).help(help)
    }

    var zoomControls: some View {
        HStack(spacing: 6) {
            iconChip("minus", help: "Zoom out") { m.setZoom(m.zoom / 1.6, anchor: anchor) }.disabled(m.zoom <= 1.001)
            Text(String(format: m.zoom < 10 ? "%.1f×" : "%.0f×", m.zoom))
                .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.6)).frame(minWidth: 38)
            iconChip("plus", help: "Zoom in") { m.setZoom(m.zoom * 1.6, anchor: anchor) }
            iconChip("arrow.left.and.right", help: "Zoom to selection") { m.zoomToSelection() }
            iconChip("arrow.up.left.and.arrow.down.right", help: "Show entire song") { m.zoomToAll() }.disabled(m.zoom <= 1.001)
        }
    }

    /// El zoom se centra en la barra de reproducción si está a la vista.
    var anchor: Double? {
        m.playhead > m.viewStart && m.playhead < m.viewStart + m.viewDur ? m.playhead : nil
    }

    func iconChip(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 26, height: 22).background(Capsule().fill(Color.white.opacity(0.12)))
        }.buttonStyle(.plain).help(help)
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
    @State private var pinchBase: Double?

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                let x0 = m.x(m.start, width: w), x1 = m.x(m.end, width: w)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in draw(ctx, size) }
                    // Capa para mover la posición de reproducción con clic o arrastre.
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
                            .onChanged { m.seek(m.time(atX: $0.location.x, width: w)) })
                    if m.playing || m.playhead > 0.001 {
                        let x = m.x(m.playhead, width: w)
                        if x >= 0 && x <= w {
                            Rectangle().fill(.white).frame(width: 2, height: h).offset(x: x - 1).opacity(0.9).allowsHitTesting(false)
                            Text(preciseTime(m.playhead))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.black.opacity(0.65)))
                                .offset(x: min(max(x - 24, 2), w - 52), y: 4).allowsHitTesting(false)
                        }
                    }
                    if x0 >= -1 && x0 <= w + 1 {
                        handle(at: x0, height: h)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
                                .onChanged { m.setStart(m.time(atX: $0.location.x, width: w)) })
                    }
                    if x1 >= -1 && x1 <= w + 1 {
                        handle(at: x1, height: h)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
                                .onChanged { m.setEnd(m.time(atX: $0.location.x, width: w)) })
                    }
                }
                .coordinateSpace(name: "wave")
                .onAppear { m.waveWidth = w }
                .onChange(of: w) { m.waveWidth = $0 }
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .frame(height: 160)
            .onHover { m.hovering = $0 }
            .gesture(MagnificationGesture()
                .onChanged { v in
                    if pinchBase == nil { pinchBase = m.zoom }
                    m.setZoom((pinchBase ?? 1) * Double(v), anchor: m.playhead > m.viewStart && m.playhead < m.viewStart + m.viewDur ? m.playhead : nil)
                }
                .onEnded { _ in pinchBase = nil })
            MiniMap(m: m).frame(height: 8)
        }
        .onAppear { m.startScrollMonitor() }
        .onDisappear { m.stopScrollMonitor() }
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        guard m.duration > 0, !m.peaks.isEmpty else { return }
        let mid = size.height / 2, pitch: CGFloat = 3
        let bars = max(1, Int(size.width / pitch))
        let perSec = Double(m.peaks.count) / m.duration
        let grad = GraphicsContext.Shading.linearGradient(Gradient(colors: [Theme.violet, Theme.pink, Theme.orange]),
                                                          startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        for i in 0..<bars {
            let t0 = m.viewStart + Double(i) / Double(bars) * m.viewDur
            let t1 = m.viewStart + Double(i + 1) / Double(bars) * m.viewDur
            let lo = max(0, Int(t0 * perSec)), hi = min(m.peaks.count - 1, max(lo, Int(t1 * perSec)))
            if lo >= m.peaks.count { break }
            let stride = max(1, (hi - lo) / 64)
            var p: Float = 0
            var k = lo
            while k <= hi { p = max(p, m.peaks[k]); k += stride }
            let bh = max(2, CGFloat(p) * mid * 0.95)
            let r = Path(roundedRect: CGRect(x: CGFloat(i) * pitch + 0.5, y: mid - bh, width: pitch - 1, height: bh * 2), cornerRadius: 1)
            let mt = (t0 + t1) / 2
            let inSel = m.covered(mt)
            switch m.mode {
            case .keep: ctx.fill(r, with: inSel ? grad : .color(.white.opacity(0.16)))
            case .remove: ctx.fill(r, with: inSel ? .color(Theme.pink.opacity(0.28)) : grad)
            }
        }
        // Límites de los cortes ya fijados.
        for c in m.cuts {
            for t in [c.start, c.end] {
                let x = m.x(t, width: size.width)
                if x >= 0 && x <= size.width { ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.cyan.opacity(0.5))) }
            }
        }
        // Rejilla: pulsos y compases; si los pulsos quedan muy juntos, solo compases.
        if let t = m.tempo {
            let pps = size.width / m.viewDur
            let beatsVisible = t.period * pps >= 7
            if beatsVisible || t.period * 4 * pps >= 7 {
                var k = max(0, Int(((m.viewStart - t.offset) / t.period).rounded(.down)))
                var time = t.offset + Double(k) * t.period
                while time <= m.viewStart + m.viewDur {
                    let isBar = k % 4 == 0
                    if time >= m.viewStart && (beatsVisible || isBar) {
                        let line = Path(CGRect(x: m.x(time, width: size.width) - 0.5, y: 0, width: 1, height: size.height))
                        ctx.fill(line, with: .color(.white.opacity(isBar ? 0.38 : 0.16)))
                    }
                    time += t.period; k += 1
                }
            }
        }
    }

    func handle(at x: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(Color.clear).frame(width: 22, height: height).contentShape(Rectangle())
            Capsule().fill(Theme.cyan).frame(width: 4, height: height)
            Capsule().fill(Theme.cyan).frame(width: 12, height: 30).overlay(Capsule().fill(.black.opacity(0.5)).frame(width: 2, height: 14))
        }
        .offset(x: x - 11)
        .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
    }
}

/// Barra de posición: muestra qué parte de la canción se ve y permite arrastrarla (solo con zoom).
struct MiniMap: View {
    @ObservedObject var m: EditorModel

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, d = max(m.duration, 0.001)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                ForEach(Array(m.regions.enumerated()), id: \.offset) { _, r in
                    Capsule().fill(Theme.cyan.opacity(0.35))
                        .frame(width: max(3, w * (r.end - r.start) / d)).offset(x: w * r.start / d)
                }
                if m.zoom > 1.001 {
                    Capsule().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                        .frame(width: max(10, w / m.zoom)).offset(x: w * m.viewStart / d)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard m.zoom > 1.001 else { return }
                m.pan(by: Double(v.location.x / w) * d - m.viewStart - m.viewDur / 2)
            })
        }
    }
}
