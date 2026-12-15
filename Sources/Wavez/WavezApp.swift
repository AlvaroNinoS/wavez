import SwiftUI

@main
struct WavezApp: App {
    @StateObject private var recorder = Recorder()
    @StateObject private var player = Player()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(recorder)
                .environmentObject(player)
                .frame(minWidth: 760, minHeight: 760)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 820, height: 880)
    }
}
