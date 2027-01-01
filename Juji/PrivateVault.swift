import Foundation
import CryptoKit
import Security

/// 私密笔记加密存储（M2）：private.json.enc = magic + version + AES-GCM sealed box。
/// 密钥为随机 256 位，存 Keychain（WhenUnlockedThisDeviceOnly，不随备份迁移）；
/// 每次保存由 CryptoKit 生成随机 nonce。解密失败/密钥缺失一律抛错，
/// 调用方负责界面报错且绝不覆盖原文件。
enum PrivateVaultError: LocalizedError {
    case keyMissing
    case keychain(OSStatus)
    case badFormat
    case unsupportedVersion(Int)
    case decryptFailed
    case encodeFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .keyMissing:
            return "私密密钥不见了（Keychain 里找不到），私密笔记暂时打不开。原文件没有被覆盖，先不要删除 App。"
        case .keychain(let status):
            return "Keychain 操作失败（状态码 \(status)），私密笔记暂时打不开。原文件没有被覆盖。"
        case .badFormat:
            return "私密文件格式不对，可能已损坏。原文件没有被覆盖，先不要删除 App。"
        case .unsupportedVersion(let version):
            return "私密文件版本 \(version) 本版还不支持。原文件没有被覆盖。"
        case .decryptFailed:
            return "私密笔记解密失败，密钥与文件对不上。原文件没有被覆盖，先不要删除 App。"
        case .encodeFailed:
            return "私密笔记打包失败，本次没有保存。"
        case .writeFailed(let message):
            return "私密笔记写入失败：\(message)"
        }
    }
}

private struct PrivateLibrary: Codable {
    var notes: [Note] = []
}

enum PrivateVault {
    private static let imageHeader = Data([0x4A, 0x55, 0x49, 0x4D, 1]) // JUIM v1

    static func isEncryptedImage(_ data: Data) -> Bool {
        data.starts(with: imageHeader.prefix(4))
    }

    static func encryptImage(_ data: Data, identity: String) throws -> Data {
        // 与笔记共用原密钥；禁止在仅有图片时悄悄生成替代密钥。
        let key = try loadKey(fileExists: true)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: Data(identity.utf8))
        guard let combined = sealed.combined else { throw PrivateVaultError.encodeFailed }
        return imageHeader + combined
    }

    static func decryptImage(_ data: Data, identity: String) throws -> Data {
        guard data.starts(with: imageHeader) else { throw PrivateVaultError.badFormat }
        let key = try loadKey(fileExists: true)
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(imageHeader.count))
            return try AES.GCM.open(box, using: key, authenticating: Data(identity.utf8))
        } catch { throw PrivateVaultError.decryptFailed }
    }

    /// 原路径原子替换，名称/引用不变。每张独立可重试，无磁盘解密临时文件。
    static func encryptImages(for notes: [Note], root: URL) throws {
        for note in notes {
            for name in note.imageNames {
                guard !name.contains("/"), !name.contains("\\"), !name.contains("..") else {
                    throw PrivateVaultError.badFormat
                }
                let url = root.appendingPathComponent(note.id.uuidString).appendingPathComponent(name)
                // 缺图作为错误报告，不把未完成迁移说成成功。
                let data = try Data(contentsOf: url)
                let identity = "\(note.id.uuidString)/\(name)"
                if isEncryptedImage(data) {
                    _ = try decryptImage(data, identity: identity)
                } else {
                    let encrypted = try encryptImage(data, identity: identity)
                    _ = try decryptImage(encrypted, identity: identity)
                    try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
                }
            }
        }
    }
    private static let magic: [UInt8] = [0x4A, 0x55, 0x4A, 0x49] // "JUJI"
    private static let formatVersion: UInt8 = 1
    private static let keychainService = "com.killerorange.juji.private"
    private static let keychainAccount = "private-notes-key-v1"

    // MARK: - 读写

    static func validateNotesEnvelope(_ data: Data) throws {
        guard data.count >= magic.count + 1 + 28,
              Array(data.prefix(magic.count)) == magic else { throw PrivateVaultError.badFormat }
        guard data[magic.count] == formatVersion else {
            throw PrivateVaultError.unsupportedVersion(Int(data[magic.count]))
        }
        _ = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count + 1))
    }

    /// 文件不存在 = 还没有私密笔记，返回空数组（不生成密钥，等第一次保存）。
    static func loadNotes(from url: URL) throws -> [Note] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let headerSize = magic.count + 1
        guard data.count > headerSize,
              Array(data.prefix(magic.count)) == magic else {
            throw PrivateVaultError.badFormat
        }
        let version = data[magic.count]
        guard version == formatVersion else {
            throw PrivateVaultError.unsupportedVersion(Int(version))
        }
        let key = try loadKey(fileExists: true)
        let sealedData = data.dropFirst(headerSize)
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: sealedData)
            plaintext = try AES.GCM.open(box, using: key)
        } catch {
            throw PrivateVaultError.decryptFailed
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let library = try? decoder.decode(PrivateLibrary.self, from: plaintext) else {
            throw PrivateVaultError.badFormat
        }
        return library.notes
    }

    static func saveNotes(_ notes: [Note], to url: URL) throws {
        let fileExists = FileManager.default.fileExists(atPath: url.path)
        let key = try loadKey(fileExists: fileExists)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let plaintext = try? encoder.encode(PrivateLibrary(notes: notes)) else {
            throw PrivateVaultError.encodeFailed
        }
        // 不传 nonce，CryptoKit 每次随机生成
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw PrivateVaultError.encodeFailed
        }
        var data = Data(magic)
        data.append(formatVersion)
        data.append(combined)
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            throw PrivateVaultError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Keychain 密钥

    /// 文件已存在却找不到密钥 = 密钥丢失，抛错，绝不生成新密钥覆盖旧文件。
    /// 文件不存在且无密钥 = 第一次用，生成随机 256 位密钥存入 Keychain。
    private static func loadKey(fileExists: Bool) throws -> SymmetricKey {
        if let existing = try readKeyFromKeychain() {
            return existing
        }
        if fileExists {
            throw PrivateVaultError.keyMissing
        }
        let key = SymmetricKey(size: .bits256)
        let keyData = key.withUnsafeBytes { Data($0) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try readKeyFromKeychain() {
            return existing
        }
        guard status == errSecSuccess else {
            throw PrivateVaultError.keychain(status)
        }
        return key
    }

    private static func readKeyFromKeychain() throws -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw PrivateVaultError.keychain(status)
        }
        return SymmetricKey(data: data)
    }
}
