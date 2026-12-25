import SwiftUI

@main
struct OpenSonosApp: App {
    @NSApplicationDelegateAdaptor(OpenSonosAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            SonosMenuView(store: appDelegate.store)
                .onAppear { appDelegate.store.menuDidOpen() }
        } label: {
            MenuBarWaveformLabel(
                isPlaying: appDelegate.store.selectedGroup?.isPlaying == true,
                bpm: appDelegate.store.waveform.currentBPM,
                fps: appDelegate.store.waveform.fps
            )
        }
        .menuBarExtraStyle(.window)

        Window("OpenSonos Settings", id: "settings") {
            SonosSettingsView(store: appDelegate.store, hotkeyManager: appDelegate.hotkeyManager, integrations: appDelegate.integrations)
        }
        .windowResizability(.contentSize)
    }
}
