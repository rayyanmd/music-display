import CryptoKit
import Foundation

public enum WebAPIConfig {
  public static let redirectURI = "http://127.0.0.1:8899/callback"
  public static let port: UInt16 = 8899
  public static let scopes = "user-read-playback-state user-read-currently-playing user-modify-playback-state"

  public static func authorizeURL(clientId: String, challenge: String, state: String) -> URL {
    var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
    c.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientId),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "scope", value: scopes),
    ]
    return c.url!
  }

  /// `path` is the HTTP request target, e.g. `/callback?code=x&state=y`.
  public static func parseCallback(path: String, expectedState: String) -> CallbackResult {
    guard let c = URLComponents(string: path), c.path == "/callback" else { return .invalid }
    let items = c.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    guard value("state") == expectedState else { return .invalid }
    if let error = value("error") { return .denied(error) }
    if let code = value("code"), !code.isEmpty { return .code(code) }
    return .invalid
  }

  /// Form-urlencodes fields, percent-encoding everything except unreserved characters.
  public static func tokenForm(_ fields: [(String, String)]) -> Data {
    let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
    return Data(fields.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&").utf8)
  }
}

public enum PKCE {
  /// 64 characters from the RFC 7636 unreserved set.
  public static func verifier() -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    var rng = SystemRandomNumberGenerator()
    return String((0..<64).map { _ in alphabet.randomElement(using: &rng)! })
  }

  /// base64url (no padding) of the SHA-256 of the verifier.
  public static func challenge(for verifier: String) -> String {
    Data(SHA256.hash(data: Data(verifier.utf8)))
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

public enum CallbackResult: Equatable {
  case code(String), denied(String), invalid
}

public struct TokenResponse: Equatable, Sendable {
  public let accessToken: String
  public let expiresIn: Int
  public let refreshToken: String?

  public init(accessToken: String, expiresIn: Int, refreshToken: String?) {
    self.accessToken = accessToken
    self.expiresIn = expiresIn
    self.refreshToken = refreshToken
  }
}

public enum TokenParse {
  public static func parse(_ data: Data) -> TokenResponse? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let access = obj["access_token"] as? String,
          let expires = obj["expires_in"] as? Int else { return nil }
    return TokenResponse(accessToken: access, expiresIn: expires, refreshToken: obj["refresh_token"] as? String)
  }

  public static func isInvalidGrant(_ data: Data) -> Bool {
    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return obj?["error"] as? String == "invalid_grant"
  }

  /// The refresh token (or client registration) is unusable: only a fresh sign-in can fix it.
  public static func needsReauth(_ data: Data) -> Bool {
    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    let e = obj?["error"] as? String
    return e == "invalid_grant" || e == "invalid_client"
  }

  /// "error: error_description" for logging; never includes any other field (tokens).
  public static func errorFields(_ data: Data) -> String {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
    return [obj["error"] as? String, obj["error_description"] as? String].compactMap { $0 }.joined(separator: ": ")
  }
}
