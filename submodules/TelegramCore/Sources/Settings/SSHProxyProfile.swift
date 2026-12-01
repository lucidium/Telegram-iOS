import Foundation
import Security
import SwiftSignalKit
#if canImport(SSHProxy)
import SSHProxy
#endif

public struct SSHProxyProfile: Codable, Equatable, Hashable {
    public var username: String
    public var credentialReference: String
    public var publicKeySHA256: Data
    public var hostKeySHA256: Data
    public var encrypted: Bool

    static let unavailable = SSHProxyProfile(username: "", credentialReference: "", publicKeySHA256: Data(), hostKeySHA256: Data(), encrypted: false)

    public init(username: String, credentialReference: String, publicKeySHA256: Data, hostKeySHA256: Data, encrypted: Bool) {
        self.username = username
        self.credentialReference = credentialReference
        self.publicKeySHA256 = publicKeySHA256
        self.hostKeySHA256 = hostKeySHA256
        self.encrypted = encrypted
    }

    public static func fingerprint(_ digest: Data) -> String {
        guard digest.count == 32 else { return "" }
        return "SHA256:" + digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    public static func digest(_ fingerprint: String) -> Data? {
        guard fingerprint.hasPrefix("SHA256:"), fingerprint.utf8.count == 50,
              let data = Data(base64Encoded: String(fingerprint.dropFirst(7)) + "="),
              self.fingerprint(data) == fingerprint else { return nil }
        return data
    }

    public static func canonicalHost(_ host: String) -> String? {
        guard !host.isEmpty, host.utf8.count <= 255, !host.utf8.contains(0) else { return nil }
        var ipv6 = in6_addr()
        let literal = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        if inet_pton(AF_INET6, literal, &ipv6) == 1 {
            var bytes = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &ipv6, &bytes, socklen_t(bytes.count)) != nil else { return nil }
            return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 { return host }
        let dns = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard dns.utf8.count <= 253, !dns.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else { return nil }
        for label in dns.split(separator: ".", omittingEmptySubsequences: false) {
            guard !label.isEmpty, label.utf8.count <= 63, label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { return nil }
        }
        return dns.lowercased()
    }
}

public enum SSHProxyKeyError: Error {
    case invalidKey, passphraseRequired, keychain
}

public struct SSHProxyImportedKey {
    public let reference = UUID().uuidString
    public let fingerprint: Data
    public let encrypted: Bool
    fileprivate let bytes: Data
    fileprivate let passphrase: String?

    public static func requiresPassphrase(_ data: Data) throws -> Bool {
        guard data.count <= 65536, let pem = String(data: data, encoding: .utf8) else { throw SSHProxyKeyError.invalidKey }
        let lines = pem.split(whereSeparator: { $0.isNewline })
        guard lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----", lines.last == "-----END OPENSSH PRIVATE KEY-----",
              let blob = Data(base64Encoded: lines.dropFirst().dropLast().joined()), blob.starts(with: "openssh-key-v1\0".utf8) else { throw SSHProxyKeyError.invalidKey }
        var offset = 15
        func field() -> Data? {
            guard offset + 4 <= blob.count else { return nil }
            let length = blob[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
            offset += 4
            guard length <= blob.count - offset else { return nil }
            defer { offset += length }
            return blob.subdata(in: offset..<offset + length)
        }
        guard let cipher = field(), let kdf = field(), let options = field() else { throw SSHProxyKeyError.invalidKey }
        let encrypted = cipher != Data("none".utf8)
        if encrypted {
            // Bound work before passing user-supplied bcrypt parameters to the library.
            guard kdf == Data("bcrypt".utf8), options.count >= 8,
                  options.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) == options.count - 8,
                  (1...1024).contains(options.suffix(4).reduce(0, { ($0 << 8) | Int($1) })) else { throw SSHProxyKeyError.invalidKey }
        } else if kdf != Data("none".utf8) || !options.isEmpty {
            throw SSHProxyKeyError.invalidKey
        }
        return encrypted
    }

    public init(data: Data, passphrase: String?) throws {
        self.encrypted = try Self.requiresPassphrase(data)
        if self.encrypted {
            guard let passphrase, !passphrase.isEmpty, !passphrase.utf8.contains(0) else { throw SSHProxyKeyError.passphraseRequired }
        }
        #if canImport(SSHProxy)
        guard let fingerprint = SSHProxyEd25519Fingerprint(data, passphrase ?? "") else { throw SSHProxyKeyError.invalidKey }
        self.fingerprint = fingerprint
        self.bytes = data
        self.passphrase = self.encrypted ? passphrase : nil
        #else
        throw SSHProxyKeyError.invalidKey
        #endif
    }
}

public enum SSHProxyIssue: Equatable {
    case unreachable, hostKeyChanged, keyMissing, keyLocked, authentication, destination, telegram
}

public enum SSHProxyCredentials {
    private static let service = "org.telegram.ssh-proxy.v1"
    private static let group = Atomic<(() -> String?)?>(value: nil)
    private static let phrases = Atomic<[String: String]>(value: [:])
    private static let issues = ValuePromise<[ProxyServerSettings: SSHProxyIssue]>([:], ignoreRepeated: true)
    private static let issueLock = NSLock()
    private static var issueValues: [ProxyServerSettings: SSHProxyIssue] = [:]

    public static func configure(privateAccessGroup: @escaping () -> String?) {
        _ = self.group.swap(privateAccessGroup)
    }

    public static func lock() { _ = self.phrases.swap([:]) }

    public static var status: Signal<[ProxyServerSettings: SSHProxyIssue], NoError> { self.issues.get() }

    static func report(_ issue: SSHProxyIssue?, server: ProxyServerSettings) {
        self.issueLock.lock()
        defer { self.issueLock.unlock() }
        if self.issueValues[server] != issue {
            self.issueValues[server] = issue
            self.issues.set(self.issueValues)
        }
    }

    private static func query(reference: String? = nil) -> [String: Any]? {
        guard let group = self.group.with({ $0 })?(), let bundle = Bundle.main.bundleIdentifier,
              !group.hasPrefix("group."), group.hasSuffix("." + bundle) else { return nil }
        var result: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccessGroup as String: group, kSecAttrService as String: self.service, kSecAttrSynchronizable as String: false]
        result[kSecAttrAccount as String] = reference
        return result
    }

    public static func store(_ key: SSHProxyImportedKey) throws {
        guard var query = self.query(reference: key.reference) else { throw SSHProxyKeyError.keychain }
        query[kSecValueData as String] = key.bytes
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw SSHProxyKeyError.keychain }
        _ = self.phrases.modify { values in
            var values = values
            values[key.reference] = key.passphrase
            return values
        }
    }

    private static func read(_ reference: String) -> (Data?, OSStatus) {
        guard var query = self.query(reference: reference) else { return (nil, errSecMissingEntitlement) }
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (item as? Data, status)
    }

    public static func unlock(_ profile: SSHProxyProfile, passphrase: String) throws {
        guard let data = self.read(profile.credentialReference).0 else { throw SSHProxyKeyError.keychain }
        let key = try SSHProxyImportedKey(data: data, passphrase: passphrase)
        guard key.fingerprint == profile.publicKeySHA256 else { throw SSHProxyKeyError.invalidKey }
        _ = self.phrases.modify { values in
            var values = values
            values[profile.credentialReference] = passphrase
            return values
        }
    }

    static func credential(_ reference: String) -> (Data?, String?, OSStatus) {
        let (data, status) = self.read(reference)
        return (data, self.phrases.with { $0[reference] }, status)
    }

    // Called on the AccountManager transaction queue after committed edits and on startup.
    static func reconcile(_ settings: ProxySettings) {
        guard var query = self.query() else { return }
        let references = Set((settings.servers + [settings.activeServer].compactMap { $0 }).compactMap { server -> String? in
            guard case let .ssh(profile) = server.connection else { return nil }
            return profile.credentialReference
        })
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess, let rows = items as? [[String: Any]] else { return }
        for row in rows {
            guard let ref = row[kSecAttrAccount as String] as? String, !references.contains(ref), let deletion = self.query(reference: ref) else { continue }
            if SecItemDelete(deletion as CFDictionary) == errSecSuccess {
                _ = self.phrases.modify { values in var values = values; values.removeValue(forKey: ref); return values }
            }
        }
    }
}
