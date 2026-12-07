import AppKit
import Combine
import Foundation
import HelperCore
import ServiceManagement

/// Wires the chosen playback source -> SendPlanner -> BLE, and display commands -> that source.
@MainActor final class Coordinator: ObservableObject {
  enum SourceKind: String { case app, webapi }

  @Published var status = "Starting…"
  @Published var nowPlaying = "Not playing"
  @Published var source: SourceKind {
    didSet {
      guard source != oldValue else { return }
      UserDefaults.standard.set(source.rawValue, forKey: Self.sourceKey)
      switchSource()
    }
  }
  @Published private(set) var webStatus = "Web API: not signed in"
  /// Mirrors `auth.state` so the menu (which observes only this object) refreshes with it.
  @Published private(set) var authState: WebAPIAuth.State
  @Published var launchAtLogin = SMAppService.mainApp.status == .enabled {
    didSet { if launchAtLogin != oldValue { applyLaunchAtLogin() } }
  }

  let auth = WebAPIAuth()
  private static let sourceKey = "source"
  private let appSource = SpotifySource()
  private let webSource: WebAPISource
  private var active: PlaybackSource
  private var webOnline = true
  private var authSub: AnyCancellable?
  private let ble = BLEClient()
  private var planner = SendPlanner(chunk: 500)
  private var ticker: Timer?
  private var artTask: Task<Void, Never>?
  private let lyricsFetcher = LyricsFetcher()
  private var lyricsTask: Task<Void, Never>?
  private var lyricsGate = LyricsGate()
  private var lyricsCache: [String: LyricsResult] = [:]
  private var lyricsOrder: [String] = []
  private static let lyricsCacheSize = 50

  private static var nowMs: UInt64 { UInt64(ProcessInfo.processInfo.systemUptime * 1000) }

  init() {
    let saved = UserDefaults.standard.string(forKey: Self.sourceKey).flatMap(SourceKind.init(rawValue:)) ?? .app
    source = saved
    authState = auth.state
    webSource = WebAPISource(auth: auth)
    active = saved == .webapi ? webSource : appSource
    webStatus = Self.describe(auth: auth.state, online: true)

    ble.onStatus = { [weak self] s in self?.status = Self.describe(s) }
    ble.onReady = { [weak self] in
      guard let self else { return }
      self.planner.chunk = self.ble.chunkSize
      self.ble.send(self.planner.resendAll(nowMs: Self.nowMs))
    }
    ble.onCommand = { [weak self] cmd in self?.active.send(cmd) }
    appSource.onChange = { [weak self] snap in self?.spotifyChanged(snap) }
    webSource.onChange = { [weak self] snap in self?.spotifyChanged(snap) }
    webSource.onOnline = { [weak self] online in
      guard let self else { return }
      self.webOnline = online
      self.refreshWebStatus()
    }
    // $state publishes before the value is stored, so use the value passed in, not auth.state.
    var previous = auth.state
    authSub = auth.$state.dropFirst().sink { [weak self] new in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.authState = new
        if new != .signedIn { self.webOnline = true }
        self.refreshWebStatus(auth: new)
        if new == .signedIn, previous != .signedIn, self.source == .webapi {
          self.webSource.stop()
          self.webSource.start()  // poll right away instead of waiting out a back-off
        }
        if new != .signedIn, previous == .signedIn, self.source == .webapi {
          self.webSource.stop()  // stop polling; don't leave the last track as a ghost
          self.spotifyChanged(nil)
        }
        previous = new
      }
    }

    ble.start()
    active.start()
    ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.ble.send(self.planner.tick(nowMs: Self.nowMs))
      }
    }
  }

  private func switchSource() {
    active.stop()
    spotifyChanged(nil)
    webOnline = true
    refreshWebStatus()
    active = source == .webapi ? webSource : appSource
    active.start()
  }

  private func refreshWebStatus(auth state: WebAPIAuth.State? = nil) {
    webStatus = Self.describe(auth: state ?? auth.state, online: webOnline)
  }

  private static func describe(auth: WebAPIAuth.State, online: Bool) -> String {
    switch auth {
    case .noClientId: "Web API: set a Client ID"
    case .signedOut: "Web API: not signed in"
    case .signedIn: online ? "Web API: signed in" : "Web API: offline"
    case .needsSignIn: "Web API: sign in again"
    case .signingIn: "Web API: signing in…"
    }
  }

  var authButtonTitle: String {
    switch authState {
    case .signedIn: "Sign out"
    case .signingIn: "Cancel sign-in"
    default: "Sign in to Spotify…"
    }
  }

  func signInOrOut() {
    if authState == .signedIn || authState == .signingIn { auth.signOut() } else { Task { await auth.signIn() } }
  }

  func promptClientId() {
    let alert = NSAlert()
    alert.messageText = "Spotify Client ID"
    alert.informativeText =
      "Paste the Client ID of your Spotify developer app. In the Spotify developer dashboard, add this Redirect URI to the app: http://127.0.0.1:8899/callback"
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
    field.stringValue = auth.clientId
    alert.accessoryView = field
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate()
    if alert.runModal() == .alertFirstButtonReturn { auth.clientId = field.stringValue }
  }

  private func spotifyChanged(_ snap: SpotifySnapshot?) {
    let out = planner.update(snap, nowMs: Self.nowMs)
    ble.send(out)
    if let snap {
      nowPlaying = "\(snap.playing ? "▶" : "⏸") \(snap.title) — \(snap.artist)"
      if out.contains(where: { if case .meta = $0 { return true } else { return false } }) {
        fetchArt(for: snap)
      }
      fetchLyrics(for: snap)
    } else {
      nowPlaying = "Not playing"
    }
  }

  private func fetchArt(for snap: SpotifySnapshot) {
    artTask?.cancel()
    guard let url = snap.artworkURL else { return }
    let uri = snap.uri
    artTask = Task { [weak self] in
      var req = URLRequest(url: url)
      req.timeoutInterval = 10
      guard let (data, _) = try? await URLSession.shared.data(for: req), !Task.isCancelled else { return }
      let jpeg = await Task.detached(priority: .utility) { ArtProcessor.jpeg160(from: data) }.value
      guard let jpeg, let self, !Task.isCancelled else { return }
      self.ble.send(self.planner.artReady(uri: uri, jpeg: jpeg))
    }
  }

  /// Once per track (retried after a network failure): cached or fetched lyrics, sent after the art.
  private func fetchLyrics(for snap: SpotifySnapshot) {
    guard lyricsGate.shouldFetch(uri: snap.uri, title: snap.title, artist: snap.artist, nowMs: Self.nowMs) else {
      return
    }
    lyricsTask?.cancel()
    let uri = snap.uri
    let art = artTask
    let cached = lyricsCache[uri]
    let fetcher = lyricsFetcher
    lyricsTask = Task { [weak self] in
      let result: LyricsResult?
      if let cached { result = cached } else { result = await fetcher.fetch(snap) }
      await art?.value  // lyrics go after the art (or after its fetch failed)
      guard let self, !Task.isCancelled else { return }
      if let result, cached == nil { self.cacheLyrics(result, for: uri) }
      self.lyricsGate.finished(uri: uri, success: result != nil, nowMs: Self.nowMs)
      if result == nil { NSLog("MusicDisplay: lyrics lookup failed (network); retrying in 30 s while it plays") }
      self.ble.send(self.planner.lyricsReady(uri: uri, result: result ?? LyricsResult.notFound))
    }
  }

  /// Only definite answers are cached; network failures are retried the next time the track plays.
  private func cacheLyrics(_ r: LyricsResult, for uri: String) {
    if lyricsCache.updateValue(r, forKey: uri) == nil { lyricsOrder.append(uri) }
    while lyricsOrder.count > Self.lyricsCacheSize { lyricsCache[lyricsOrder.removeFirst()] = nil }
  }

  private func applyLaunchAtLogin() {
    do {
      if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      NSLog("MusicDisplay: launch at login failed: \(error.localizedDescription)")
      launchAtLogin = SMAppService.mainApp.status == .enabled
    }
  }

  private static func describe(_ s: BLEClient.Status) -> String {
    switch s {
    case .bluetoothOff: "Bluetooth is off or not allowed"
    case .scanning: "Searching for display…"
    case .connecting: "Connecting…"
    case .connected(let name): "Connected to \(name)"
    }
  }
}
