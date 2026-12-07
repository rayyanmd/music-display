import Foundation
import Testing
@testable import HelperCore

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

@Test func needsReauthCoversInvalidGrantAndInvalidClient() {
  #expect(TokenParse.needsReauth(Data(#"{"error":"invalid_grant"}"#.utf8)))
  #expect(TokenParse.needsReauth(Data(#"{"error":"invalid_client","error_description":"Invalid client"}"#.utf8)))
  #expect(!TokenParse.needsReauth(Data(#"{"error":"server_error"}"#.utf8)))
  #expect(!TokenParse.needsReauth(Data("not json".utf8)))
  #expect(TokenParse.errorFields(Data(#"{"error":"invalid_client","error_description":"Invalid client","access_token":"SECRET"}"#.utf8))
          == "invalid_client: Invalid client")
  #expect(TokenParse.errorFields(Data("junk".utf8)) == "")
}

@Test func tokenFormEncodes() {
  #expect(String(decoding: WebAPIConfig.tokenForm([("redirect_uri", "http://127.0.0.1:8899/callback"), ("a", "b c")]), as: UTF8.self)
          == "redirect_uri=http%3A%2F%2F127.0.0.1%3A8899%2Fcallback&a=b%20c")
}
