import Foundation

/// Turns a Spotify Web API `GET /v1/me/player` body into a `SpotifySnapshot`.
public enum WebAPIParse {
  private struct Image: Decodable { var url: String?; var width: Int? }
  private struct Named: Decodable { var name: String? }
  private struct Album: Decodable { var name: String?; var images: [Image]? }
  private struct Item: Decodable {
    var uri: String?
    var name: String?
    var duration_ms: Double?
    var artists: [Named]?
    var album: Album?
    var show: Named?
    var images: [Image]?
  }
  private struct Player: Decodable {
    var is_playing: Bool?
    var progress_ms: Double?
    var item: Item?
  }

  /// nil when nothing is playing (empty body, null item such as an ad, bad JSON).
  /// `latencyMs` is added to the progress while playing, capped at the duration.
  public static func player(_ data: Data, latencyMs: UInt32 = 0) -> SpotifySnapshot? {
    guard let p = try? JSONDecoder().decode(Player.self, from: data),
          let item = p.item, let uri = item.uri, !uri.isEmpty else { return nil }
    let playing = p.is_playing ?? false
    let duration = SpotifyParse.clampMs(item.duration_ms ?? 0)
    var position = SpotifyParse.clampMs(p.progress_ms ?? 0)
    if playing { position = min(position &+ latencyMs, max(duration, position)) }
    let isEpisode = item.show != nil
    let artist = isEpisode
      ? item.show?.name ?? ""
      : (item.artists ?? []).compactMap(\.name).joined(separator: ", ")
    let album = isEpisode ? item.show?.name ?? "" : item.album?.name ?? ""
    let images = isEpisode ? item.images : item.album?.images
    return SpotifySnapshot(
      uri: uri, title: item.name ?? "", artist: artist, album: album,
      durationMs: duration, positionMs: position, playing: playing,
      artworkURL: pickImage(images ?? []))
  }

  /// Smallest image at least 160 px wide, else the largest.
  private static func pickImage(_ images: [Image]) -> URL? {
    let sized = images.compactMap { i -> (URL, Int)? in
      guard let s = i.url, let u = URL(string: s) else { return nil }
      return (u, i.width ?? 0)
    }
    let big = sized.filter { $0.1 >= 160 }.min { $0.1 < $1.1 }
    return (big ?? sized.max { $0.1 < $1.1 })?.0
  }
}

public enum PlayerCommandRequest {
  public static func request(for c: DisplayCommand, playing: Bool) -> (method: String, path: String) {
    switch c {
    case .playPause: return ("PUT", playing ? "/v1/me/player/pause" : "/v1/me/player/play")
    case .next: return ("POST", "/v1/me/player/next")
    case .prev: return ("POST", "/v1/me/player/previous")
    }
  }
}

/// How long to wait before the next `/me/player` poll.
public struct PollSchedule: Sendable {
  public var errorStreak = 0
  public static let afterCommand: TimeInterval = 0.3

  public init() {}

  public mutating func success(playing: Bool) -> TimeInterval {
    errorStreak = 0
    return playing ? 1 : 5
  }

  /// A server-provided `retryAfter` wins over the streak rule.
  public mutating func failure(retryAfter: TimeInterval?) -> TimeInterval {
    errorStreak += 1
    if let retryAfter { return retryAfter }
    return errorStreak >= 3 ? 15 : 5
  }
}
