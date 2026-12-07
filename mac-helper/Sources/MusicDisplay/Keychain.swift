import Foundation
import Security

/// Stores the Spotify refresh token as a generic password item.
enum Keychain {
  private static let service = "com.musicdisplay.helper.spotify"
  private static let account = "refresh_token"

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  static func read() -> String? {
    var q = query
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func write(_ token: String) {
    let data = Data(token.utf8)
    let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var q = query
      q[kSecValueData as String] = data
      let addStatus = SecItemAdd(q as CFDictionary, nil)
      if addStatus != errSecSuccess { NSLog("MusicDisplay: Keychain add failed (\(addStatus))") }
    } else if status != errSecSuccess {
      NSLog("MusicDisplay: Keychain update failed (\(status))")
    }
  }

  static func delete() {
    SecItemDelete(query as CFDictionary)
  }
}
