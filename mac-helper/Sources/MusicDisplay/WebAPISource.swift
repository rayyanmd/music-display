import Foundation
import HelperCore

/// Polls Spotify's Web API `/me/player` and sends playback commands to it.
@MainActor final class WebAPISource: PlaybackSource {
  private static let base = "https://api.spotify.com"

  var onChange: ((SpotifySnapshot?) -> Void)?
  /// false only on network trouble; signed-out is not "offline".
  var onOnline: ((Bool) -> Void)?

  private let auth: WebAPIAuth
  private var schedule = PollSchedule()
  private var last: SpotifySnapshot?
  private var loop: Task<Void, Never>?

  init(auth: WebAPIAuth) { self.auth = auth }

  func start() {
    guard loop == nil else { return }
    startLoop(after: 0)
  }

  func stop() {
    loop?.cancel()
    loop = nil
    // Forget the last snapshot so a restart re-publishes an identical (e.g. paused) one.
    last = nil
    schedule = PollSchedule()
  }

  func send(_ c: DisplayCommand) {
    let (method, path) = PlayerCommandRequest.request(for: c, playing: last?.playing ?? false)
    Task { [weak self] in
      guard let self else { return }
      guard let token = await self.auth.accessToken(),
            let url = URL(string: Self.base + path) else { return }
      var req = URLRequest(url: url, timeoutInterval: 10)
      req.httpMethod = method
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      req.httpBody = Data()
      do {
        let (_, resp) = try await URLSession.shared.data(for: req)
        if let code = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
          NSLog("MusicDisplay: Web API command \(path) failed: HTTP \(code)")
          if code == 401 { self.auth.invalidateAccessToken() }
        }
      } catch {
        NSLog("MusicDisplay: Web API command \(path) failed: \(error.localizedDescription)")
      }
      // Wake the loop only if it is still running (stop() may have run meanwhile).
      if self.loop != nil { self.startLoop(after: PollSchedule.afterCommand) }
    }
  }

  /// Replaces any current loop (and its in-flight request) so only one runs at a time.
  private func startLoop(after delay: TimeInterval) {
    loop?.cancel()
    loop = Task { [weak self] in
      var wait = delay
      while !Task.isCancelled {
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard !Task.isCancelled, let self else { return }
        let next = await self.poll()
        guard !Task.isCancelled else { return }
        wait = next
      }
    }
  }

  /// One poll; returns the delay before the next one.
  private func poll() async -> TimeInterval {
    for attempt in 0..<2 {
      guard let token = await auth.accessToken() else {
        if auth.state == .signedIn { onOnline?(false) }  // refresh failing while "signed in"
        return schedule.failure(retryAfter: nil)
      }
      var req = URLRequest(
        url: URL(string: Self.base + "/v1/me/player?additional_types=episode")!, timeoutInterval: 10)
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      let started = ContinuousClock.now
      let data: Data
      let http: HTTPURLResponse
      do {
        let (d, r) = try await URLSession.shared.data(for: req)
        guard let h = r as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        data = d
        http = h
      } catch {
        if Task.isCancelled { return 0 }
        NSLog("MusicDisplay: Web API poll failed: \(error.localizedDescription)")
        onOnline?(false)
        return schedule.failure(retryAfter: nil)
      }
      if Task.isCancelled { return 0 }
      let elapsed = ContinuousClock.now - started
      let rttMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)

      switch http.statusCode {
      case 200:
        onOnline?(true)
        let snap = WebAPIParse.player(data, latencyMs: UInt32(clamping: max(0, rttMs / 2)))
        publish(snap)
        return schedule.success(playing: snap?.playing ?? false)
      case 204:
        onOnline?(true)
        publish(nil)
        return schedule.success(playing: false)
      case 401 where attempt == 0:
        auth.invalidateAccessToken()
        continue
      case 429:
        onOnline?(true)
        let secs = http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return schedule.failure(retryAfter: secs.map { TimeInterval(max(1, $0)) })
      default:
        NSLog("MusicDisplay: Web API poll failed: HTTP \(http.statusCode)")
        onOnline?(false)
        return schedule.failure(retryAfter: nil)
      }
    }
    return schedule.failure(retryAfter: nil)
  }

  private func publish(_ snap: SpotifySnapshot?) {
    guard snap != last else { return }
    last = snap
    onChange?(snap)
  }
}
