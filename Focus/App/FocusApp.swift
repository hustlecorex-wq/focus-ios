import SwiftUI

/// Focus for iPhone: the Chrome extension's search filter as a small browser. Every web search is
/// asked first and a junk one never loads; Google and YouTube results show only what is useful;
/// Shorts and the feeds stay shut. See README.md in this folder.
@main
struct FocusApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.fg)
                .task {
                    Place.shared.resume()
                    model.demo(CommandLine.arguments)
                }
        }
        .onChange(of: phase) { _, next in
            switch next {
            case .active: Place.shared.resume()
            case .background: Place.shared.pause()
            default: break
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if model.browsing {
                BrowserScreen().transition(.opacity)
            } else {
                HomeView().transition(.opacity)
            }
            if let block = model.block {
                BlockedView(block: block)
                    .id(block.id)
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.browsing)
        .animation(.easeOut(duration: 0.18), value: model.block?.id)
    }
}
