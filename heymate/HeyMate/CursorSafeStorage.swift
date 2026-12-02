import CommonCrypto
import Foundation
import Security

/// Grok Build (the Cursor app) keeps its sign-in token encrypted at rest as
/// `cursor-safe-storage:v1:` + base64 of Chromium's safe-storage blob:
/// "v10" + AES-128-CBC, keyed by PBKDF2-SHA1 of the "Cursor Safe Storage"
/// Keychain password. Reading that password asks the person once.
nonisolated enum CursorSafeStorage {
    static let prefix = "cursor-safe-storage:v1:"
    static let keychainService = "Cursor Safe Storage"
    /// Set after the person allowed access once, so background refreshes may read it.
    static let allowedKey = "notchUsage.cursorSafeStorageAllowed"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedPassword: Data?

    static func isEncrypted(_ value: String) -> Bool { value.hasPrefix(prefix) }

    /// Decrypts a stored token. Throws `keychainAccess` when the key is not
    /// available without asking and `interactive` is false.
    static func decrypt(_ value: String, interactive: Bool,
                        defaults: UserDefaults = .standard) throws -> String {
        guard isEncrypted(value) else { return value }
        let password = try self.password(interactive: interactive, defaults: defaults)
        guard let token = decrypt(value, password: password) else { throw NotchUsageFailure.signIn }
        return token
    }

    static func decrypt(_ value: String, password: Data) -> String? {
        guard isEncrypted(value),
              let blob = Data(base64Encoded: String(value.dropFirst(prefix.count))),
              blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        let cipher = blob.dropFirst(3)
        var key = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        let derived = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                                         saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                         keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        guard derived == kCCSuccess else { return nil }
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var output = Data(count: cipher.count + kCCBlockSizeAES128)
        var written = 0
        let outputCapacity = output.count
        let status = output.withUnsafeMutableBytes { outBytes in
            cipher.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, kCCKeySizeAES128, ivBytes.baseAddress,
                                inBytes.baseAddress, cipher.count, outBytes.baseAddress, outputCapacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return String(data: output.prefix(written), encoding: .utf8)
    }

    private static func password(interactive: Bool, defaults: UserDefaults) throws -> Data {
        lock.lock()
        let cached = cachedPassword
        lock.unlock()
        if let cached { return cached }
        // The item belongs to Grok Build, so macOS asks before sharing it. Never
        // ask from a background refresh until the person has allowed it once.
        guard interactive || defaults.bool(forKey: allowedKey) else { throw NotchUsageFailure.keychainAccess }
        var result: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty else {
            if status == errSecAuthFailed || status == errSecUserCanceled || status == errSecInteractionNotAllowed {
                defaults.set(false, forKey: allowedKey)
                throw NotchUsageFailure.keychainAccess
            }
            throw NotchUsageFailure.signIn
        }
        lock.lock()
        cachedPassword = data
        lock.unlock()
        defaults.set(true, forKey: allowedKey)
        return data
    }
}
