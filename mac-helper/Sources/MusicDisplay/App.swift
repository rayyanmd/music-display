import AppKit
import SwiftUI

@main
struct MusicDisplayApp: App {
  @StateObject private var coordinator = Coordinator()

  var body: some Scene {
    MenuBarExtra {
      Text(coordinator.status)
      Text(coordinator.nowPlaying)
      Divider()
      Picker("Source", selection: $coordinator.source) {
        Text("Spotify app").tag(Coordinator.SourceKind.app)
        Text("Spotify Web API").tag(Coordinator.SourceKind.webapi)
      }
      .pickerStyle(.menu)
      if coordinator.source == .webapi {
        Text(coordinator.webStatus)
        Button(coordinator.authState == .signedIn ? "Sign out" : "Sign in to Spotify…") {
          coordinator.signInOrOut()
        }
        .disabled(coordinator.authState == .signingIn || coordinator.authState == .noClientId)
      }
      Button("Set Spotify Client ID…") { coordinator.promptClientId() }
      Divider()
      Toggle("Launch at login", isOn: $coordinator.launchAtLogin)
      Divider()
      Button("Quit Music Display") { NSApplication.shared.terminate(nil) }
        .keyboardShortcut("q")
    } label: {
      Image(systemName: coordinator.status.hasPrefix("Connected") ? "music.note.tv.fill" : "music.note.tv")
    }
    .menuBarExtraStyle(.menu)
  }
}
