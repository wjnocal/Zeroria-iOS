import Foundation
import Security
import CryptoKit

struct LocalVault: Sendable {
    private let service: String
    init(_ purpose: String) { service = ReaderIdentity.keychainNamespace + "." + purpose }
    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }
    func load<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        guard let bytes = try read(key) else { return nil }
        return try JSONDecoder().decode(T.self, from: bytes)
    }
    func read(_ key: String) throws -> Data? {
        var match = query(key)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &value)
        #if targetEnvironment(macCatalyst)
        if status == errSecMissingEntitlement || status == errSecItemNotFound {
            return try DeviceSecret(service, key).read()
        }
        #else
        if status == errSecItemNotFound { return nil }
        #endif
        guard status == errSecSuccess, let data = value as? Data else { throw Self.vaultError(status) }
        return data
    }
    func save<T: Encodable>(_ data: T, key: String) throws {
        try write(JSONEncoder().encode(data), key: key)
    }
    func write(_ bytes: Data, key: String) throws {
        let match = query(key)
        let fields = [kSecValueData as String: bytes as Any,
                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as Any]
        var status = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(match.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        #if targetEnvironment(macCatalyst)
        if status == errSecMissingEntitlement {
            try DeviceSecret(service, key).write(bytes)
            return
        }
        #endif
        guard status == errSecSuccess else { throw Self.vaultError(status) }
        #if targetEnvironment(macCatalyst)
        try DeviceSecret(service, key).remove()
        #endif
    }
    private static func vaultError(_ status: OSStatus) -> MangaError {
        #if DEBUG
        if ProcessInfo.processInfo.readerIsTesting { print("Keychain OSStatus", status) }
        #endif
        return .noKeychain
    }
    func remove(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        #if targetEnvironment(macCatalyst)
        guard [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) else { throw Self.vaultError(status) }
        try DeviceSecret(service, key).remove()
        #else
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.vaultError(status) }
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Local Mac builds without a provisioning profile cannot use the data
/// protection keychain. Keep only a hardware-wrapped key and HPKE ciphertext
/// inside the sandbox. Never fall back for a locked keychain or other errors.
struct DeviceSecret {
    private struct Box: Codable {
        let deviceKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
    }
    let file: URL
    private let context: Data
    init(_ service: String, _ key: String, directory: URL = ReaderIdentity.storageRoot) {
        context = Data("Zeroria vault 1\u{0}\(service)\u{0}\(key)".utf8)
        file = directory.appendingPathComponent("DeviceSecrets", isDirectory: true)
            .appendingPathComponent(AndroidBookArchive.sha256(context))
    }
    func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try open(JSONDecoder().decode(Box.self, from: Data(contentsOf: file)))
    }
    private func open(_ box: Box) throws -> Data {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: box.deviceKey)
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256,
                                           info: context, encapsulatedKey: box.encapsulatedKey)
        return try recipient.open(box.ciphertext)
    }
    func write(_ bytes: Data) throws {
        guard SecureEnclave.isAvailable,
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)
        else { throw MangaError.noKeychain }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: context)
        let box = try Box(deviceKey: key.dataRepresentation, encapsulatedKey: sender.encapsulatedKey, ciphertext: sender.seal(bytes))
        guard try open(box) == bytes else { throw MangaError.noKeychain }
        var parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try parent.setResourceValues(flags)
        try JSONEncoder().encode(box).write(to: file, options: .atomic)
    }
    func remove() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
#endif
