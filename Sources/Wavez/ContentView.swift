import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

enum Theme {
    static let bg = Color(red: 0.04, green: 0.04, blue: 0.06)
    static let card = Color.white.opacity(0.055)
    static let cyan = Color(red: 0.13, green: 0.83, blue: 0.93)
    static let pink = Color(red: 1.0, green: 0.24, blue: 0.51)
    static let violet = Color(red: 0.55, green: 0.36, blue: 0.97)
    static let orange = Color(red: 1.0, green: 0.55, blue: 0.2)
    static let brand = LinearGradient(colors: [violet, pink, orange], startPoint: .leading, endPoint: .trailing)
}

struct ContentView: View {
    @EnvironmentObject var rec: Recorder

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            Circle().fill(Theme.violet.opacity(0.28)).blur(radius: 140).frame(width: 420).offset(x: -300, y: -300)
            Circle().fill(Theme.pink.opacity(0.18)).blur(radius: 140).frame(width: 380).offset(x: 320, y: 260)
            VStack(spacing: 22) {
                header
                if rec.tab == .recorder {
                    HStack(spacing: 16) { SystemCard(); MicCard() }
                    Stage()
                    if let e = rec.error { ErrorBanner(error: e) }
                    RecordingsList()
                } else {
                    EditorTab()
                }
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 24)
        }
    }

    var header: some View {
        ZStack {
            TabSwitcher()
            HStack(spacing: 10) {
            WavezLogo().frame(width: 92, height: 49)
            Spacer()
            Button { NSWorkspace.shared.open(Recorder.folder) } label: {
                Label("Open folder", systemImage: "folder").font(.system(size: 12, weight: .medium))
            }.buttonStyle(.plain).focusable(false).foregroundStyle(.white.opacity(0.6))
            }
        }.padding(.top, 14)
    }
}

struct TabSwitcher: View {
    @EnvironmentObject var rec: Recorder
    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases) { tab in
                let on = rec.tab == tab
                Button { rec.tab = tab } label: {
                    Label(tab.title, systemImage: tab.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .foregroundStyle(on ? .white : .white.opacity(0.55))
                        .background(Capsule().fill(on ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Color.clear)))
                }.buttonStyle(.plain).focusable(false)
            }
        }
        .padding(4).background(Capsule().fill(Theme.card)).overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .animation(.easeOut(duration: 0.15), value: rec.tab)
    }
}

/// Logo Wavez (SVG negro) teñido con el degradado de la marca.
struct WavezLogo: View {
    private static let image: NSImage? = Bundle.main.url(forResource: "Wavez-logo", withExtension: "svg").flatMap { NSImage(contentsOf: $0) }
    var body: some View {
        if let img = Self.image {
            Theme.brand.mask(Image(nsImage: img).resizable().scaledToFit())
        } else {
            Text("Wavez").font(.system(size: 26, weight: .heavy, design: .rounded)).foregroundStyle(Theme.brand)
        }
    }
}

// MARK: - Source cards

struct SourceCard<Content: View>: View {
    let title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String, color: Color
    @Binding var enabled: Bool
    let level: Float
    let locked: Bool
    @ViewBuilder var picker: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(enabled ? color : Color.white.opacity(0.1)).frame(width: 40, height: 40)
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(enabled ? .black.opacity(0.8) : .white.opacity(0.5))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
                Toggle("", isOn: $enabled).toggleStyle(.switch).tint(color).labelsHidden().disabled(locked)
            }
            LevelBar(level: enabled ? level : 0, color: color)
            picker.disabled(locked || !enabled).opacity(enabled ? 1 : 0.4)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(enabled ? color.opacity(0.75) : Color.white.opacity(0.08), lineWidth: 1.5))
        .shadow(color: enabled ? color.opacity(0.25) : .clear, radius: 18)
        .animation(.easeOut(duration: 0.2), value: enabled)
    }
}

struct LevelBar: View {
    let level: Float, color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [color.opacity(0.6), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, g.size.width * CGFloat(level)))
            }
        }.frame(height: 6).animation(.linear(duration: 0.05), value: level)
    }
}

struct SystemCard: View {
    @EnvironmentObject var rec: Recorder
    var body: some View {
        SourceCard(title: "Internal audio", subtitle: "What plays on your Mac", icon: "speaker.wave.3.fill", color: Theme.cyan,
                   enabled: $rec.systemEnabled, level: rec.systemLevel, locked: rec.phase != .idle) {
            Picker("", selection: $rec.selectedApp) {
                Text("Entire system").tag(String?.none)
                Divider()
                ForEach(rec.apps) { Text($0.name).tag(String?.some($0.id)) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
}

struct MicCard: View {
    @EnvironmentObject var rec: Recorder
    var body: some View {
        SourceCard(title: "External audio", subtitle: "Microphone or input", icon: "mic.fill", color: Theme.pink,
                   enabled: $rec.micEnabled, level: rec.micLevel, locked: rec.phase != .idle) {
            Picker("", selection: $rec.micID) {
                if rec.mics.isEmpty { Text("No devices").tag("") }
                ForEach(rec.mics, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
}

// MARK: - Stage (waveform + record button)

struct Stage: View {
    @EnvironmentObject var rec: Recorder
    var recording: Bool { rec.phase == .recording }

    var body: some View {
        VStack(spacing: 16) {
            Waveform(sys: rec.systemHistory, mic: rec.micHistory, active: recording)
                .frame(height: 110)
            HStack(spacing: 28) {
                Text(timeString(rec.elapsed))
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .foregroundStyle(recording ? .white : .white.opacity(0.35))
                    .frame(width: 150, alignment: .trailing)
                RecordButton()
                Text(status).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                    .frame(width: 150, alignment: .leading)
            }
        }
        .padding(.vertical, 18).padding(.horizontal, 20)
        .background(RoundedRectangle(cornerRadius: 22).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.white.opacity(0.08)))
    }

    var status: LocalizedStringKey {
        switch rec.phase {
        case .idle: rec.canRecord ? "Ready to record" : "Turn on a source"
        case .recording: "Recording…"
        case .saving: "Saving…"
        }
    }
}

func timeString(_ t: TimeInterval) -> String {
    let s = Int(t); return String(format: "%02d:%02d", s / 60, s % 60)
}

struct RecordButton: View {
    @EnvironmentObject var rec: Recorder
    @State private var pulse = false
    var recording: Bool { rec.phase == .recording }

    var body: some View {
        Button { rec.toggle() } label: {
            ZStack {
                if recording {
                    Circle().stroke(Theme.pink.opacity(0.5), lineWidth: 3).frame(width: 86, height: 86)
                        .scaleEffect(pulse ? 1.25 : 1).opacity(pulse ? 0 : 1)
                }
                Circle().fill(Theme.brand).frame(width: 78, height: 78).shadow(color: Theme.pink.opacity(0.5), radius: 16)
                if rec.phase == .saving { ProgressView().controlSize(.small).tint(.white) }
                else {
                    RoundedRectangle(cornerRadius: recording ? 5 : 15).fill(.white)
                        .frame(width: recording ? 26 : 30, height: recording ? 26 : 30)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!rec.canRecord && rec.phase != .recording)
        .opacity(rec.canRecord || rec.phase != .idle ? 1 : 0.35)
        .keyboardShortcut(.space, modifiers: [])
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: recording)
        .onChange(of: recording) { on in
            pulse = false
            if on { withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { pulse = true } }
        }
    }
}

struct Waveform: View {
    let sys: [Float], mic: [Float], active: Bool
    var body: some View {
        Canvas { ctx, size in
            let n = sys.count, mid = size.height / 2
            let step = size.width / CGFloat(n)
            for i in 0..<n {
                let x = CGFloat(i) * step + step / 2
                let up = max(2, CGFloat(sys[i]) * mid), down = max(2, CGFloat(mic[i]) * mid)
                let fade = 0.25 + 0.75 * Double(i) / Double(n)
                var p = Path(); p.addRoundedRect(in: CGRect(x: x - step * 0.3, y: mid - up, width: step * 0.6, height: up), cornerSize: CGSize(width: 2, height: 2))
                ctx.fill(p, with: .color(Theme.cyan.opacity(active ? fade : 0.15)))
                var q = Path(); q.addRoundedRect(in: CGRect(x: x - step * 0.3, y: mid, width: step * 0.6, height: down), cornerSize: CGSize(width: 2, height: 2))
                ctx.fill(q, with: .color(Theme.pink.opacity(active ? fade : 0.15)))
            }
        }
    }
}

// MARK: - Error

struct ErrorBanner: View {
    let error: WavezError
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.orange)
            Text(error.localizedDescription).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
            Spacer()
            if error == .screenPermission || error == .micPermission {
                Button("Open Settings") {
                    let pane = error == .micPermission ? "Privacy_Microphone" : "Privacy_ScreenCapture"
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }.buttonStyle(.borderedProminent).tint(Theme.orange).controlSize(.small)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.orange.opacity(0.4)))
    }
}

// MARK: - Recordings

struct RecordingsList: View {
    @EnvironmentObject var rec: Recorder
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("RECORDINGS").font(.system(size: 11, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.4))
            if rec.recordings.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.badge.mic").font(.system(size: 28)).foregroundStyle(.white.opacity(0.25))
                    Text("No recordings yet").font(.system(size: 13)).foregroundStyle(.white.opacity(0.4))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) { ForEach(rec.recordings) { RecordingRow(r: $0) } }
                }
            }
        }.frame(maxHeight: .infinity)
    }
}

struct RecordingRow: View {
    @EnvironmentObject var rec: Recorder
    @EnvironmentObject var player: Player
    let r: Recording
    @State private var hover = false
    var playing: Bool { player.current == r.url }

    var body: some View {
        HStack(spacing: 14) {
            Button { player.toggle(r.url) } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .bold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(playing ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Color.white.opacity(0.1))))
                    .foregroundStyle(.white)
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 5) {
                Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                if playing { LevelBar(level: Float(player.progress), color: Theme.violet) }
                else { Text(timeString(r.duration)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.45)) }
            }
            Spacer()
            HStack(spacing: 14) {
                Button { player.stop(); rec.edit(r) } label: { Image(systemName: "scissors") }.help("Edit")
                Button { NSWorkspace.shared.activateFileViewerSelecting([r.url]) } label: { Image(systemName: "magnifyingglass") }
                    .help("Show in Finder")
                ShareLink(item: r.url) { Image(systemName: "square.and.arrow.up") }.help("Share")
                Button { if playing { player.stop() }; rec.trash(r) } label: { Image(systemName: "trash") }.help("Move to Trash")
            }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.55)).opacity(hover || playing ? 1 : 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14).fill(hover ? Color.white.opacity(0.09) : Theme.card))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}
