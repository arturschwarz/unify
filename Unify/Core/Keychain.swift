import Foundation
import Security

/// Secrets (the Spotify stored credential, the Google and SoundCloud sessions) live in the login
/// keychain, never in preferences or logs.
///
/// Unify never asks for keychain access. Its items trust the Unify build that saved them; a program they
/// do not trust (a build signed otherwise, or the test runner) would get a password prompt, so it gets
/// nothing instead and the account reads as signed out.
enum Keychain {
    private static let service = appIdentifier

    /// Under tests the app's code runs in Xcode's test runner: it gets a store of its own, in memory,
    /// and never touches the keychain. Live tests run without an account anyway.
    private static let testing = NSClassFromString("XCTestCase") != nil
    private static let lock = NSLock()
    nonisolated(unsafe) private static var memory: [String: Data] = [:]

    /// Turns the keychain's prompts off for this process, once, before its first use: a read that
    /// would need one fails at once instead.
    private static let noPrompts: Void = {
        #if os(macOS)
        _ = SecKeychainSetUserInteractionAllowed(false)
        #endif
    }()

    static func save(_ data: Data, account: String) {
        if testing { return lock.withLock { memory[account] = data } }
        noPrompts
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load(account: String) -> Data? {
        if testing { return lock.withLock { memory[account] } }
        noPrompts
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func delete(account: String) {
        if testing { return lock.withLock { memory[account] = nil } }
        noPrompts
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func saveJSON(_ object: JSONObject, account: String) { save(jsonData(object), account: account) }

    static func loadJSON(account: String) -> JSONObject? {
        load(account: account).flatMap { try? parseJSONObject($0) }
    }
}
