import Foundation
import Testing
@testable import HelperCore

private let trackJSON = #"""
{"is_playing":true,"progress_ms":30000,"currently_playing_type":"track",
 "item":{"type":"track","uri":"spotify:track:abc","name":"Song","duration_ms":225000,
  "artists":[{"name":"A"},{"name":"B"}],
  "album":{"name":"Alb","images":[{"url":"https://i/640","width":640,"height":640},{"url":"https://i/300","width":300,"height":300},{"url":"https://i/64","width":64,"height":64}]}}}
"""#

@Test func parsesTrack() throws {
  let s = try #require(WebAPIParse.player(Data(trackJSON.utf8)))
  #expect(s == SpotifySnapshot(uri: "spotify:track:abc", title: "Song", artist: "A, B", album: "Alb",
                               durationMs: 225000, positionMs: 30000, playing: true,
                               artworkURL: URL(string: "https://i/300")))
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
  #expect(s.artworkURL == URL(string: "https://i/e"))  // the only image, 640 >= 160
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
