import SwiftUI

@main
struct SolfinApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    private var appState: AppState { lifecycle.appState }
    private var nowPlaying: NowPlaying { lifecycle.nowPlaying }

    init() {
        URLCache.shared = URLCache(memoryCapacity: 128 * 1024 * 1024,
                                   diskCapacity: 1024 * 1024 * 1024,
                                   diskPath: "solfin-images")
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView().environmentObject(appState).environmentObject(nowPlaying)
                .preferredColorScheme(.dark)
                .background(SolfinDesign.solarBackground)
                .frame(minWidth: 600, minHeight: 480)
        }
        .windowStyle(.titleBar)
        .commands { CommandGroup(replacing: .newItem) {} }

        Settings {
            SettingsView().environmentObject(appState).environmentObject(nowPlaying)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var nowPlaying: NowPlaying
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Group {
            if appState.isSignedIn { AppShellView() }
            else { LoginView() }
        }
        .task { await appState.validateStoredSession() }
        // Playback keeps running when the window closes; AppLifecycle stops it on quit.
        .onAppear {
            AppLifecycle.shared?.openWindowAction = openWindow
            AppLifecycle.shared?.openSettingsAction = openSettings
        }
        .animation(.easeInOut(duration: 0.25), value: appState.isSignedIn)
    }
}
