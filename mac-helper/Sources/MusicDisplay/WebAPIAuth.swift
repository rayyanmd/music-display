import AppKit
import Foundation
import HelperCore

/// Spotify PKCE sign-in and access-token management for the Web API source.
/// The refresh token lives only in the Keychain; the access token only in memory.
@MainActor
final class WebAPIAuth: ObservableObject {
  enum State: Equatable { case noClientId, signedOut, signedIn, needsSignIn, signingIn }

  private enum TokenResult {
    case ok(TokenResponse)
    case invalidGrant
    case failed
  }

  private static let clientIdKey = "spotifyClientId"
  private static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!

  @Published private(set) var state: State

  private var cachedToken: String?
  private var expiry = Date.distantPast
  private var refreshTask: Task<String?, Never>?
  private var loopback: LoopbackServer?
  private var pendingCancel: Task<Void, Never>?  // signOut's listener teardown; signIn waits for it
  private var generation = 0  // bumped on sign-out so in-flight work is discarded

  init() {
    let id = Self.storedClientId()
    if id.isEmpty { state = .noClientId } else if Keychain.read() != nil { state = .signedIn } else { state = .signedOut }
  }

  var clientId: String {
    get { Self.storedClientId() }
    set {
      let new = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard new != clientId else { return }
      UserDefaults.standard.set(new, forKey: Self.clientIdKey)
      signOut()
    }
  }

  private static func storedClientId() -> String {
    (UserDefaults.standard.string(forKey: clientIdKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func signOut() {
    generation += 1
    if let old = loopback { pendingCancel = Task { await old.cancel() } }
    loopback = nil
    refreshTask?.cancel()
    refreshTask = nil
    cachedToken = nil
    expiry = .distantPast
    Keychain.delete()
    state = clientId.isEmpty ? .noClientId : .signedOut
  }

  func signIn() async {
    let id = clientId
    guard !id.isEmpty else { state = .noClientId; return }
    // A new sign-in supersedes any abandoned one: stop its listener and discard its result.
    generation += 1
    let gen = generation
    refreshTask?.cancel()
    refreshTask = nil
    state = .signingIn
    if let old = loopback {
      loopback = nil
      pendingCancel = Task { await old.cancel() }
    }
    await pendingCancel?.value  // wait until the old listener has released the port
    guard gen == generation else { return }

    let verifier = PKCE.verifier()
    let oauthState = PKCE.verifier()
    let url = WebAPIConfig.authorizeURL(clientId: id, challenge: PKCE.challenge(for: verifier), state: oauthState)

    let server = LoopbackServer()
    loopback = server
    guard await server.start(), gen == generation else {
      await server.cancel()
      if loopback === server { loopback = nil }
      NSLog("MusicDisplay: could not start the Spotify sign-in listener")
      if gen == generation { state = .signedOut }
      return
    }
    let waiting = Task { await server.waitForCallback(timeout: 300) }
    NSWorkspace.shared.open(url)
    let target = await waiting.value
    if loopback === server { loopback = nil }

    var code: String?
    if let target, case .code(let c) = WebAPIConfig.parseCallback(path: target, expectedState: oauthState) { code = c }
    guard gen == generation else { return }
    guard let code else {
      NSLog("MusicDisplay: Spotify sign-in did not complete")
      state = .signedOut
      return
    }

    let form = WebAPIConfig.tokenForm([
      ("grant_type", "authorization_code"),
      ("code", code),
      ("redirect_uri", WebAPIConfig.redirectURI),
      ("client_id", id),
      ("code_verifier", verifier),
    ])
    let result = await Self.tokenRequest(form)
    guard gen == generation else { return }
    guard case .ok(let t) = result, let refresh = t.refreshToken else {
      NSLog("MusicDisplay: Spotify token exchange failed")
      state = .signedOut
      return
    }
    Keychain.write(refresh)
    store(t)
    state = .signedIn
    NSLog("MusicDisplay: Spotify signed in")
  }

  func accessToken() async -> String? {
    if let t = cachedToken, expiry.timeIntervalSinceNow > 60 { return t }
    if let task = refreshTask { return await task.value }
    guard let refresh = Keychain.read(), !clientId.isEmpty else { return nil }
    let id = clientId
    let gen = generation
    let task = Task { await self.refresh(refreshToken: refresh, clientId: id, generation: gen) }
    refreshTask = task
    return await task.value
  }

  func invalidateAccessToken() {
    cachedToken = nil
    expiry = .distantPast
  }

  private func refresh(refreshToken: String, clientId: String, generation gen: Int) async -> String? {
    let form = WebAPIConfig.tokenForm([
      ("grant_type", "refresh_token"),
      ("refresh_token", refreshToken),
      ("client_id", clientId),
    ])
    let result = await Self.tokenRequest(form)
    guard gen == generation else { return nil }
    refreshTask = nil
    switch result {
    case .ok(let t):
      store(t)
      if let rotated = t.refreshToken { Keychain.write(rotated) }
      if state != .signingIn { state = .signedIn }
      return t.accessToken
    case .invalidGrant:
      NSLog("MusicDisplay: Spotify rejected the stored credentials; sign-in needed")
      Keychain.delete()
      cachedToken = nil
      expiry = .distantPast
      state = .needsSignIn
      return nil
    case .failed:
      return nil
    }
  }

  private func store(_ t: TokenResponse) {
    cachedToken = t.accessToken
    expiry = Date().addingTimeInterval(TimeInterval(t.expiresIn))
  }

  private static func tokenRequest(_ form: Data) async -> TokenResult {
    var req = URLRequest(url: tokenURL)
    req.httpMethod = "POST"
    req.timeoutInterval = 10
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = form
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse else {
      NSLog("MusicDisplay: Spotify token request failed: network error")
      return .failed
    }
    if http.statusCode == 200, let t = TokenParse.parse(data) { return .ok(t) }
    if (400..<500).contains(http.statusCode), TokenParse.needsReauth(data) { return .invalidGrant }
    NSLog("MusicDisplay: Spotify token request failed: HTTP \(http.statusCode) \(TokenParse.errorFields(data))")
    return .failed
  }
}
