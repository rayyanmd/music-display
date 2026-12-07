import Foundation
import HelperCore

/// A now-playing source that can also forward display commands to the player.
@MainActor protocol PlaybackSource: AnyObject {
  var onChange: ((SpotifySnapshot?) -> Void)? { get set }
  func start()
  func stop()
  func send(_ c: DisplayCommand)
}
