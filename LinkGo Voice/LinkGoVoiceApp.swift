import SwiftUI

@main
struct LinkGoVoiceApp: App {
    @StateObject private var appState = LinkGoViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(appState)
                .preferredColorScheme(appState.themeMode.colorScheme)
                .onOpenURL { url in
                    appState.handleIncomingDeepLink(url)
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            appState.handleScenePhaseChange(newPhase)
        }
    }
}
