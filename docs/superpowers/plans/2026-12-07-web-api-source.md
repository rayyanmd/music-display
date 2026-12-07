# Spotify Web API Source Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a menu-selectable "Spotify Web API" source to the Mac helper, next to the existing "Spotify app" source. The new source signs in with PKCE, polls `/me/player`, and sends display commands as Web API calls.

**Architecture:** Pure logic goes in `HelperCore` with Swift Testing tests: PKCE, URLs, callback and token parsing, player JSON parsing and the poll schedule. App glue goes in `MusicDisplay`: Keychain, the loopback server, `WebAPIAuth`, `WebAPISource` and menu wiring. Both sources produce `SpotifySnapshot`, so `SendPlanner`, art and lyrics stay unchanged.

**Tech Stack:** Swift 6, SwiftPM, Foundation `URLSession`, CryptoKit, Network.framework (`NWListener`), Security (Keychain), SwiftUI `MenuBarExtra`, AppKit `NSAlert`. No third-party packages.

**Spec:** `docs/superpowers/specs/2026-12-07-web-api-source-design.md`

## Global Constraints
- macOS 14+, Swift 6 strict concurrency, no new package dependencies.
- Redirect URI exactly `http://127.0.0.1:8899/callback`.
- Scopes exactly `user-read-playback-state user-read-currently-playing user-modify-playback-state`.
- Refresh token only in Keychain, generic password, service `com.musicdisplay.helper.spotify`, account `refresh_token`. Access token is kept in memory only. Never log tokens.
- UserDefaults keys: `source` (`"app"` | `"webapi"`, default `"app"`) and `spotifyClientId`.
- Poll intervals: 1 s playing, 5 s paused or idle or after an error, 15 s after 3 or more consecutive errors, and `Retry-After` (default 5 s) on 429. Poll again 0.3 s after a command.
- Only hosts `accounts.spotify.com` and `api.spotify.com` are new.
- Spotify-app mode behaves exactly as before.
- Run tests with `scripts/test.sh` from `mac-helper/`.

## Review Focus
- **Ads, private session or a local file:** `item` is `null` or has no `album.images`. Expect no crash. A null item gives nil (nothing playing). A missing image gives `artworkURL == nil`. Task 2 pins both.
- **Sign-in tab closed, or the user denies access:** the callback carries `error=access_denied`, or nothing arrives. The listener must stop (5 min timeout), port 8899 must be free again, and the menu must stay usable. Task 1 pins the parse; Task 3 covers the timeout manually.
- **Callback with the wrong `state`:** a stray or old browser tab hits the callback. The helper rejects it and does not exchange the code. Task 1 pins it.
- **Revoked app access:** the refresh gets `400 invalid_grant`. The helper deletes the Keychain item and the menu says "sign in again". It must not retry in a loop. Task 1 pins the detection.
- **Network down while in Web API mode:** keep the last snapshot (don't blank the display), back off to 5 s and then 15 s, and show "offline". Task 2 pins the schedule.

---

### Task 1: Auth core (pure)

**Files:**
- Create: `mac-helper/Sources/HelperCore/WebAPIAuthCore.swift`
- Test: `mac-helper/Tests/HelperCoreTests/WebAPIAuthCoreTests.swift`

**Interfaces:**
- Produces:
  - `public enum WebAPIConfig { static let redirectURI = "http://127.0.0.1:8899/callback"; static let port: UInt16 = 8899; static let scopes = "user-read-playback-state user-read-currently-playing user-modify-playback-state" }`
  - `public enum PKCE { static func verifier() -> String; static func challenge(for verifier: String) -> String }`. The verifier is 64 chars from `[A-Za-z0-9-._~]`. The challenge is base64url SHA-256 with no padding.
  - `public static func WebAPIConfig.authorizeURL(clientId: String, challenge: String, state: String) -> URL`. It points to `https://accounts.spotify.com/authorize` with `response_type=code, client_id, redirect_uri, code_challenge_method=S256, code_challenge, state, scope`.
  - `public enum CallbackResult: Equatable { case code(String), denied(String), invalid }`
  - `public static func WebAPIConfig.parseCallback(path: String, expectedState: String) -> CallbackResult`. `path` is the request target, for example `/callback?code=x&state=y`.
  - `public struct TokenResponse: Equatable, Sendable { accessToken: String; expiresIn: Int; refreshToken: String? }`
  - `public enum TokenParse { static func parse(_ data: Data) -> TokenResponse?; static func isInvalidGrant(_ data: Data) -> Bool }`
  - `public static func WebAPIConfig.tokenForm(_ fields: [(String, String)]) -> Data`. It form-urlencodes the fields, percent-encoding everything except unreserved characters.

- [ ] **Step 1: Write failing tests**

```swift
@Test func pkceChallengeMatchesRFC7636Example() {
  #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
          == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
}
@Test func pkceVerifierShape() {
  let v = PKCE.verifier()
  #expect(v.count == 64)
  #expect(v.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) })
  #expect(PKCE.verifier() != v)
}
@Test func authorizeURLHasAllParams() throws {
  let u = WebAPIConfig.authorizeURL(clientId: "cid", challenge: "ch", state: "st")
  let q = Dictionary(uniqueKeysWithValues: try #require(URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems).map { ($0.name, $0.value ?? "") })
  #expect(u.host == "accounts.spotify.com" && u.path == "/authorize")
  #expect(q == ["response_type": "code", "client_id": "cid", "redirect_uri": "http://127.0.0.1:8899/callback",
               "code_challenge_method": "S256", "code_challenge": "ch", "state": "st",
               "scope": "user-read-playback-state user-read-currently-playing user-modify-playback-state"])
}
@Test func callbackParsing() {
  #expect(WebAPIConfig.parseCallback(path: "/callback?code=abc&state=s1", expectedState: "s1") == .code("abc"))
  #expect(WebAPIConfig.parseCallback(path: "/callback?code=abc&state=WRONG", expectedState: "s1") == .invalid)
  #expect(WebAPIConfig.parseCallback(path: "/callback?error=access_denied&state=s1", expectedState: "s1") == .denied("access_denied"))
  #expect(WebAPIConfig.parseCallback(path: "/favicon.ico", expectedState: "s1") == .invalid)
}
@Test func tokenParsing() throws {
  let t = try #require(TokenParse.parse(Data(#"{"access_token":"A","token_type":"Bearer","expires_in":3600,"refresh_token":"R","scope":"x"}"#.utf8)))
  #expect(t == TokenResponse(accessToken: "A", expiresIn: 3600, refreshToken: "R"))
  #expect(TokenParse.parse(Data(#"{"access_token":"A","expires_in":3600}"#.utf8))?.refreshToken == nil)
  #expect(TokenParse.parse(Data("{}".utf8)) == nil)
  #expect(TokenParse.isInvalidGrant(Data(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#.utf8)))
  #expect(!TokenParse.isInvalidGrant(Data(#"{"error":"server_error"}"#.utf8)))
}
@Test func tokenFormEncodes() {
  #expect(String(decoding: WebAPIConfig.tokenForm([("redirect_uri", "http://127.0.0.1:8899/callback"), ("a", "b c")]), as: UTF8.self)
          == "redirect_uri=http%3A%2F%2F127.0.0.1%3A8899%2Fcallback&a=b%20c")
}
```

- [ ] **Step 2: Run `scripts/test.sh --filter WebAPIAuthCore`.** Expected: it fails to compile because the symbols are undefined.
- [ ] **Step 3: Implement `WebAPIAuthCore.swift`** with the interfaces above. Use `CryptoKit.SHA256`, use `SystemRandomNumberGenerator` for the verifier, and use `URLComponents` to build and parse URLs. Add `public init` on `TokenResponse`.
- [ ] **Step 4: Run `scripts/test.sh`.** Expected: all tests pass, old and new.
- [ ] **Step 5: Commit** with `git commit -m "feat(mac): PKCE, auth URL, callback and token parsing for Web API"`.

### Task 2: Player parsing and poll schedule (pure)

**Files:**
- Create: `mac-helper/Sources/HelperCore/WebAPIPlayer.swift`
- Test: `mac-helper/Tests/HelperCoreTests/WebAPIPlayerTests.swift`

**Interfaces:**
- Consumes: `SpotifySnapshot` and `SpotifyParse.clampMs` (internal, same module).
- Produces:
  - `public enum WebAPIParse { static func player(_ data: Data, latencyMs: UInt32 = 0) -> SpotifySnapshot? }`. `latencyMs` is added to `progress_ms` only when `is_playing` is true, capped at `duration_ms`.
  - `public enum PlayerCommandRequest { static func request(for c: DisplayCommand, playing: Bool) -> (method: String, path: String) }`. It maps playPause to `PUT /v1/me/player/pause` when playing and `PUT /v1/me/player/play` otherwise, next to `POST /v1/me/player/next`, and prev to `POST /v1/me/player/previous`.
  - `public struct PollSchedule: Sendable { var errorStreak: Int; mutating func success(playing: Bool) -> TimeInterval; mutating func failure(retryAfter: TimeInterval?) -> TimeInterval; static let afterCommand: TimeInterval = 0.3 }`

- [ ] **Step 1: Write failing tests** with small inline JSON fixtures.

```swift
let trackJSON = #"""
{"is_playing":true,"progress_ms":30000,"currently_playing_type":"track",
 "item":{"type":"track","uri":"spotify:track:abc","name":"Song","duration_ms":225000,
  "artists":[{"name":"A"},{"name":"B"}],
  "album":{"name":"Alb","images":[{"url":"https://i/640","width":640,"height":640},{"url":"https://i/300","width":300,"height":300},{"url":"https://i/64","width":64,"height":64}]}}}
"""#
@Test func parsesTrack() throws {
  let s = try #require(WebAPIParse.player(Data(trackJSON.utf8)))
  #expect(s == SpotifySnapshot(uri: "spotify:track:abc", title: "Song", artist: "A, B", album: "Alb",
                               durationMs: 225000, positionMs: 30000, playing: true, artworkURL: URL(string: "https://i/300")))
}
@Test func latencyAddedOnlyWhilePlayingAndCapped() throws {
  #expect(try #require(WebAPIParse.player(Data(trackJSON.utf8), latencyMs: 150)).positionMs == 30150)
  let paused = trackJSON.replacingOccurrences(of: #""is_playing":true"#, with: #""is_playing":false"#)
  #expect(try #require(WebAPIParse.player(Data(paused.utf8), latencyMs: 150)).positionMs == 30000)
  let nearEnd = trackJSON.replacingOccurrences(of: #""progress_ms":30000"#, with: #""progress_ms":224950"#)
  #expect(try #require(WebAPIParse.player(Data(nearEnd.utf8), latencyMs: 150)).positionMs == 225000)
}
@Test func parsesEpisode() throws {
  let j = #"{"is_playing":false,"progress_ms":5000,"item":{"type":"episode","uri":"spotify:episode:e1","name":"Ep","duration_ms":60000,"show":{"name":"Show"},"images":[{"url":"https://i/e","width":640,"height":640}]}}"#
  let s = try #require(WebAPIParse.player(Data(j.utf8)))
  #expect(s.title == "Ep" && s.artist == "Show" && s.album == "Show" && !s.playing)
  #expect(s.artworkURL == URL(string: "https://i/e"))  // the only image, 640 ≥ 160
}
@Test func nullItemAndEmptyBodyAreNothingPlaying() {
  #expect(WebAPIParse.player(Data(#"{"is_playing":true,"progress_ms":0,"item":null,"currently_playing_type":"ad"}"#.utf8)) == nil)
  #expect(WebAPIParse.player(Data()) == nil)
  #expect(WebAPIParse.player(Data("garbage".utf8)) == nil)
}
@Test func missingImagesGiveNoArt() throws {
  let j = #"{"is_playing":true,"progress_ms":1,"item":{"type":"track","uri":"spotify:local:x","name":"L","duration_ms":1000,"artists":[],"album":{"name":"","images":[]}}}"#
  let s = try #require(WebAPIParse.player(Data(j.utf8)))
  #expect(s.artworkURL == nil && s.artist == "")
}
@Test func commandMapping() {
  #expect(PlayerCommandRequest.request(for: .playPause, playing: true) == ("PUT", "/v1/me/player/pause"))
  #expect(PlayerCommandRequest.request(for: .playPause, playing: false) == ("PUT", "/v1/me/player/play"))
  #expect(PlayerCommandRequest.request(for: .next, playing: true) == ("POST", "/v1/me/player/next"))
  #expect(PlayerCommandRequest.request(for: .prev, playing: false) == ("POST", "/v1/me/player/previous"))
}
@Test func pollScheduleBacksOff() {
  var p = PollSchedule()
  #expect(p.success(playing: true) == 1)
  #expect(p.success(playing: false) == 5)
  #expect(p.failure(retryAfter: nil) == 5)
  #expect(p.failure(retryAfter: nil) == 5)
  #expect(p.failure(retryAfter: nil) == 15)
  #expect(p.failure(retryAfter: 30) == 30)
  #expect(p.success(playing: true) == 1 && p.errorStreak == 0)
}
```

- [ ] **Step 2: Run `scripts/test.sh --filter WebAPIPlayer`.** Expected: it fails to compile.
- [ ] **Step 3: Implement `WebAPIPlayer.swift`.** Decode with `JSONDecoder` into private `Decodable` structs, with all item fields optional. A null or absent `item`, or an empty `uri`, gives nil. For the image choice, take the smallest image whose `width` is at least 160. If there is none, take the largest. With no images, the result is nil. A `retryAfter` wins over the streak rule.
- [ ] **Step 4: Run `scripts/test.sh`.** Expected: all tests pass.
- [ ] **Step 5: Commit** with `git commit -m "feat(mac): parse Web API player state; poll schedule and command mapping"`.

### Task 3: Keychain, loopback server and `WebAPIAuth` (app)

**Files:**
- Create: `mac-helper/Sources/MusicDisplay/Keychain.swift`
- Create: `mac-helper/Sources/MusicDisplay/LoopbackServer.swift`
- Create: `mac-helper/Sources/MusicDisplay/WebAPIAuth.swift`

**Interfaces:**
- Consumes: everything in Task 1.
- Produces:
  - `enum Keychain { static func read() -> String?; static func write(_ token: String); static func delete() }`. It uses the service and account from Global Constraints and `kSecClassGenericPassword`.
  - `final class LoopbackServer`. `func waitForCallback(timeout: TimeInterval) async -> String?` listens on `127.0.0.1:WebAPIConfig.port`, reads the first request line of each connection, and replies `200 text/html` with "Music Display: you can close this tab." for `/callback…` and 404 for anything else. It returns the request target of the first `/callback` request, or nil on timeout or bind failure, and always cancels the listener before returning.
  - `@MainActor final class WebAPIAuth: ObservableObject`
    - `enum State: Equatable { case noClientId, signedOut, signedIn, needsSignIn, signingIn }`
    - `@Published private(set) var state: State`
    - `var clientId: String` is backed by UserDefaults `spotifyClientId` (trimmed). Setting it to a different value signs out.
    - `func signIn() async`, which flows PKCE → `NSWorkspace.shared.open(authorizeURL)` → `LoopbackServer.waitForCallback(timeout: 300)` → `parseCallback` → token exchange → `Keychain.write`. On any failure it returns to `.signedOut`.
    - `func signOut()`
    - `func accessToken() async -> String?` returns the cached token if it has more than 60 s left. Otherwise it refreshes with `grant_type=refresh_token, refresh_token, client_id` and stores a rotated refresh token. On `invalid_grant` it calls `Keychain.delete()` and sets `.needsSignIn`, returning nil. On a network failure it returns nil and keeps the state.
    - `func invalidateAccessToken()` is called by the source after a 401.
    - The initial state is `.noClientId` when the client ID is empty, `.signedIn` when Keychain has a token, and `.signedOut` otherwise.

- [ ] **Step 1: Implement `Keychain.swift`.** Use `SecItemCopyMatching`, `SecItemAdd` or `SecItemUpdate`, and `SecItemDelete`.
- [ ] **Step 2: Implement `LoopbackServer.swift`** with `NWListener(using: .tcp)` and `requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 8899)`. Bridge it to async with `withCheckedContinuation` and guard against resuming twice.
- [ ] **Step 3: Implement `WebAPIAuth.swift`.** Token requests are `POST https://accounts.spotify.com/api/token` with `Content-Type: application/x-www-form-urlencoded`, a body from `WebAPIConfig.tokenForm`, and a 10 s timeout. Serialize refreshes so concurrent callers await one in-flight `Task`.
- [ ] **Step 4: Build with `swift build`.** Expected: it compiles with no warnings in the new files.
- [ ] **Step 5: Commit** with `git commit -m "feat(mac): Spotify PKCE sign-in with loopback callback and Keychain refresh token"`.

### Task 4: `PlaybackSource` and `WebAPISource` (app)

**Files:**
- Create: `mac-helper/Sources/MusicDisplay/PlaybackSource.swift`
- Create: `mac-helper/Sources/MusicDisplay/WebAPISource.swift`
- Modify: `mac-helper/Sources/MusicDisplay/SpotifySource.swift`. Add `stop()`, which removes observers and invalidates the timer, and conform it to the protocol.

**Interfaces:**
- Consumes: `WebAPIAuth.accessToken()` and `invalidateAccessToken()` (Task 3), plus `WebAPIParse`, `PlayerCommandRequest` and `PollSchedule` (Task 2).
- Produces:
  - `@MainActor protocol PlaybackSource: AnyObject { var onChange: ((SpotifySnapshot?) -> Void)? { get set }; func start(); func stop(); func send(_ c: DisplayCommand) }`
  - `@MainActor final class WebAPISource: PlaybackSource`. `init(auth: WebAPIAuth)`. `@Published`-free; it reports connectivity via `var onOnline: ((Bool) -> Void)?`.

- [ ] **Step 1: Write `PlaybackSource.swift`** and conform `SpotifySource`. `stop()` must leave it restartable.
- [ ] **Step 2: Implement `WebAPISource`.**
  - The poll loop is a single `Task` that runs `poll()`, sleeps for the interval the schedule returns, and repeats until cancelled. `stop()` cancels it.
  - `poll()`:
    - Get a token. If there is none, publish nothing new and use `failure(nil)`.
    - Send `GET https://api.spotify.com/v1/me/player?additional_types=episode` with a 10 s timeout and measure the round trip.
    - On 200, publish `WebAPIParse.player(data, latencyMs: rtt/2)`. On 204, publish nil. On 401, call `invalidateAccessToken()` and retry once. On 429, call `failure(Retry-After)`. On other errors or a network failure, keep the last snapshot, call `failure(nil)` and send `onOnline(false)`. Any success sends `onOnline(true)`.
    - Publish only when the snapshot differs from the last one, using `SpotifySnapshot` `Equatable`. A position-only change while playing still publishes: `SendPlanner` filters jitter.
  - `send(_:)`: build the request with `PlayerCommandRequest.request(for:playing: last?.playing ?? false)`, using an empty body and a bearer token. Log errors with `NSLog` and no token. Then wake the loop after `PollSchedule.afterCommand`: cancel the current sleep and reschedule.
- [ ] **Step 3: Build with `swift build`.** Expected: it compiles.
- [ ] **Step 4: Commit** with `git commit -m "feat(mac): Web API playback source with polling and controls"`.

### Task 5: Menu, source switching, README and end-to-end check

**Files:**
- Modify: `mac-helper/Sources/MusicDisplay/Coordinator.swift`
- Modify: `mac-helper/Sources/MusicDisplay/App.swift`
- Modify: `README.md`. Add a "Spotify Web API (spotatui and other devices)" section to Getting started that covers the dashboard redirect URI, "Set Spotify Client ID…", "Sign in to Spotify…" and the fact that phone playback also shows.

**Interfaces:**
- Consumes: Tasks 3 and 4.
- Produces, on `Coordinator`:
  - `enum SourceKind: String { case app, webapi }`
  - `@Published var source: SourceKind`, persisted to `source`. Its `didSet` runs `switchSource()`.
  - `let auth: WebAPIAuth`
  - `@Published var webStatus: String`
  - `func promptClientId()`

- [ ] **Step 1: Update `Coordinator`.**
  - Hold `private var active: PlaybackSource`. Route `ble.onCommand` to `active.send`.
  - `switchSource()` calls `active.stop()` and `spotifyChanged(nil)`, then builds the new source, sets `onChange` and calls `start()`.
  - Keep `nowPlaying` text "Not playing" for both sources.
  - Derive `webStatus` from `auth.state` and `onOnline`, using exactly these strings: "Web API: set a Client ID", "Web API: not signed in", "Web API: signed in", "Web API: sign in again", "Web API: signing in…", "Web API: offline".
  - When auth becomes `.signedIn` while in Web API mode, restart polling right away.
  - `promptClientId()` shows an `NSAlert` with an `NSTextField` accessory, prefilled with the current client ID. Its informative text is: "Paste the Client ID of your Spotify developer app. In the Spotify developer dashboard, add this Redirect URI to the app: http://127.0.0.1:8899/callback". Call `NSApp.activate()` before `runModal()`.
- [ ] **Step 2: Update the `App.swift` menu** to match the spec's menu layout:
  - A `Picker("Source", selection: $coordinator.source)` with "Spotify app" and "Spotify Web API", using `.pickerStyle(.menu)`.
  - In Web API mode, show `Text(coordinator.webStatus)` and a "Sign in to Spotify…" or "Sign out" button, depending on `auth.state`. Disable it while `.signingIn` or `.noClientId`.
  - Always show "Set Spotify Client ID…".
- [ ] **Step 3: Run `scripts/test.sh`, then `swift build`.** Expected: all tests pass and the build succeeds.
- [ ] **Step 4: Run the manual end-to-end check** after `scripts/bundle.sh`:
  1. Spotify-app mode still shows the desktop app's track, and the buttons work.
  2. Switch to Web API mode, set the Client ID and sign in. The browser shows "you can close this tab", and the menu shows "signed in".
  3. With spotatui playing, the display shows title, art and progress within about 1 s. A seek from spotatui is reflected within about 1 s, and ⏮ ⏯ ⏭ control spotatui.
  4. Quit and relaunch: it is still signed in and still in Web API mode.
  5. Turn Wi-Fi off: the menu shows "offline" and the display keeps the last track. Turn Wi-Fi back on and it recovers.
  6. Sign out: polling stops, and "not signed in" is shown.
- [ ] **Step 5: Commit** with `git commit -m "feat(mac): source picker for Spotify app vs Web API; README setup"`.
