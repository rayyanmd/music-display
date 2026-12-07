# Spotify Web API source for the Mac helper — design

Status: approved in conversation · 2026-12-07 · extends `2026-11-26-now-playing-display-design.md`. No protocol or firmware change.

## Intent
The user listens through **spotatui** (a terminal Spotify client that plays audio itself through librespot) as well as the Spotify desktop app. The helper only reads the desktop app today (AppleScript), so spotatui playback never reaches the display. The user wants a menu choice in the helper to switch sources, and wants spotatui covered by reading **the Spotify Web API**, not by talking to spotatui itself. The Android helper comes later; this is Mac only.

## Goals
- A **Source** picker in the menu bar menu: **Spotify app** (today's AppleScript path) or **Spotify Web API**. The choice persists across restarts.
- In Web API mode, the display shows whatever is playing on the user's Spotify account (spotatui, the desktop app, any Connect device), with title, artist, album, art, progress and lyrics as today.
- Changes and seeks show within about 1 s.
- ⏮ ⏯ ⏭ on the display control playback through the Web API.
- A one-time sign-in; the user stays signed in across restarts.

## Non-goals
- Reading spotatui directly (MCP, `spotatui pb`, Lua plugins). *(user's choice: rejected)*
- Automatic switching between sources. The user picks manually.
- Filtering by device. Playback on the phone also shows in Web API mode, under the "● Mac" badge. *(user accepted)*
- Sharing or reading spotatui's saved login.
- Changes to the firmware or to `protocol/PROTOCOL.md`.

## Anti-goals
- Spotify-app mode getting worse or gaining any network dependency.
- The helper burning through Spotify's rate limit or hammering it while it returns errors.
- A sign-in that silently breaks: the menu must say when the user has to sign in again.
- Secrets (refresh/access tokens) stored in plain files or logs.

## Constraints
- Spotify requires a registered developer app. The user already has one (spotatui uses it). They add a redirect URI `http://127.0.0.1:8899/callback` in the Spotify developer dashboard and paste the app's **Client ID** into the helper once. Spotify only allows loopback **IP literals** (not `localhost`) for http redirects.
- Auth uses **Authorization Code with PKCE** (no client secret in the helper).
- Scopes: `user-read-playback-state user-read-currently-playing user-modify-playback-state`.
- Playback control endpoints need Premium (the user has it).
- Privacy: the only new hosts are `accounts.spotify.com` and `api.spotify.com`. Art still comes from Spotify's image CDN, lyrics from LRCLIB as before.
- Swift 6, SwiftPM, no Xcode, no third-party packages. Pure logic goes in `HelperCore` with tests.

## Approaches considered
| Approach | Trade-off | Status |
|---|---|---|
| **Helper signs in to the Spotify Web API itself and polls `/me/player`** | Exact position, art and controls for any device, ~1 s latency; needs a login and internet | **Chosen** |
| spotatui MCP (fast) + `spotatui pb` (album, progress) + oEmbed (art) | No login, but seeks show ~15 s late and play/pause takes seconds | Rejected by user |
| `spotatui pb` only, polled every 4–5 s | Simplest, but 4–8 s late on every change | Rejected |
| spotatui Lua plugin pushing state to the helper | Possibly instant, but plugin API unverified and ties us to spotatui | Not pursued |

## Design

### Menu (App.swift)
```
Connected to NowPlaying-1A2B
▶ Song — Artist
──────────────
Source            ▸  ✓ Spotify app
                       Spotify Web API
Web API: signed in as <display name>     (only in Web API mode)
Sign in to Spotify… / Sign out           (only in Web API mode)
Set Spotify Client ID…
──────────────
Launch at login
Quit Music Display
```
- Status line states: "Web API: set a Client ID", "Web API: not signed in", "Web API: signed in", "Web API: sign in again" (refresh rejected), "Web API: offline" (network errors).
- "Set Spotify Client ID…" shows an `NSAlert` with a text field, prefilled with the current value, and a note naming the redirect URI to add in the dashboard.

### Source switching (Coordinator)
- A `PlaybackSource` protocol with `start()`, `stop()`, `send(DisplayCommand)`, and `onChange: (SpotifySnapshot?) -> Void`. `SpotifySource` (existing) and the new `WebAPISource` conform.
- Switching stops the old source, publishes `nil` (the display shows paused/stopped), then starts the new one. Lyrics/art pipelines are unchanged because both sources produce `SpotifySnapshot`.
- The choice is stored in `UserDefaults` (`source = "app" | "webapi"`, default `"app"`).

### Sign-in (WebAPIAuth)
- PKCE verifier: 64 random URL-safe chars; challenge = base64url(SHA-256(verifier)) (CryptoKit). Random `state` checked on callback.
- On "Sign in…": start a one-shot HTTP listener on `127.0.0.1:8899` (Network.framework `NWListener`), open the authorize URL in the browser, wait for `GET /callback?code=…&state=…` (or `error=…`), reply with a short "You can close this tab" page, stop the listener. Time out after 5 minutes.
- Exchange the code at `POST https://accounts.spotify.com/api/token` (form: `grant_type=authorization_code, code, redirect_uri, client_id, code_verifier`).
- Store the **refresh token in the Keychain** (generic password, service `com.musicdisplay.helper.spotify`). Keep the access token and its expiry in memory only. Spotify may return a new refresh token on refresh; store it when it does.
- Refresh when the access token is within 60 s of expiry or on a 401. If refresh returns `invalid_grant`, delete the Keychain item and show "sign in again".
- "Sign out" deletes the Keychain item and stops polling.

### Polling (WebAPISource)
- `GET https://api.spotify.com/v1/me/player?additional_types=episode`.
  - `200`: parse into `SpotifySnapshot`. Tracks: `uri, name, artists[].name joined ", ", album.name, duration_ms, progress_ms, is_playing`, art = the smallest `album.images` entry ≥ 160 px wide (else the largest). Episodes: artist = `show.name`, album = `show.name`, art from `images`. Item `null` (ads, private session): treat as nothing playing.
  - `204`: nothing playing → `nil`.
  - `401`: refresh once and retry; `429`: wait `Retry-After` seconds (default 5); other errors/network failure: keep the last snapshot, back off to 5 s, show "offline".
- Interval: **1 s while playing, 5 s while paused or idle**, 15 s after repeated errors. Only one request in flight at a time.
- Latency compensation: add half the request round trip to `progress_ms` while playing, so the planner's 750 ms seek tolerance doesn't fire on jitter.
- After a display command, poll again 300 ms later.

### Controls
- ⏯: `PUT /v1/me/player/pause` if the last snapshot is playing, else `PUT /v1/me/player/play`.
- ⏭ `POST /v1/me/player/next`, ⏮ `POST /v1/me/player/previous`.
- Errors (no active device, 403 non-Premium) are logged, not shown.

### Pure, tested pieces (HelperCore)
- `PKCE` (challenge from verifier, URL-safe alphabet), `WebAPIAuthURL` builder, callback query parser (code/state/error).
- Token response parsing (access token, expiry, optional refresh token, `invalid_grant` detection).
- `WebAPIParse.player(Data) -> SpotifySnapshot?` covering track, episode, null item, missing images, image choice.
- `PollSchedule` (next interval from playing/paused/error streak, `Retry-After`).

## Left to the builder
- Exact file split in `MusicDisplay/` (e.g. `WebAPISource.swift`, `WebAPIAuth.swift`, `LoopbackServer.swift`, `Keychain.swift`).
- Wording of alerts and the browser "done" page.
- README section explaining the one-time dashboard setup.
