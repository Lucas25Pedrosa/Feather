import Foundation
import Security
import CryptoKit
import SwiftUI

enum FullyLocalTLSError: LocalizedError {
    case malformed, wrongHost, invalidDates, untrusted, keyMismatch, olderCertificate, keychain
    var errorDescription: String? {
        switch self {
        case .malformed: return "Certificado SSL ou chave em formato inválido."
        case .wrongHost: return "O certificado não corresponde ao domínio Fully Local."
        case .invalidDates: return "O certificado recebido não está dentro do período de validade."
        case .untrusted: return "Não foi possível validar a cadeia do certificado localmente."
        case .keyMismatch: return "A chave privada não corresponde ao certificado."
        case .olderCertificate: return "O servidor forneceu um certificado mais antigo. O certificado local foi preservado."
        case .keychain: return "Não foi possível armazenar a autenticação no Keychain."
        }
    }
}

// A bounded DER reader for the X.509 fields not exposed by Security on iOS.
private struct TLSASN1 {
    let tag: UInt8
    let bytes: Data

    static func read(_ data: [UInt8], _ offset: inout Int) throws -> TLSASN1 {
        guard offset >= 0, offset + 2 <= data.count else { throw FullyLocalTLSError.malformed }
        let tag = data[offset]
        offset += 1
        let first = Int(data[offset])
        offset += 1
        var length = first
        if first >= 128 {
            let count = first & 127
            guard count > 0, count <= 4, count <= data.count - offset else {
                throw FullyLocalTLSError.malformed
            }
            length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(data[offset])
                offset += 1
            }
        }
        guard length <= data.count - offset else { throw FullyLocalTLSError.malformed }
        let value = Data(data[offset..<(offset + length)])
        offset += length
        return TLSASN1(tag: tag, bytes: value)
    }

    static func single(_ data: Data) throws -> TLSASN1 {
        let bytes = Array(data)
        var index = 0
        let result = try read(bytes, &index)
        guard index == bytes.count else { throw FullyLocalTLSError.malformed }
        return result
    }

    func children() throws -> [TLSASN1] {
        let values = Array(bytes)
        var offset = 0
        var result: [TLSASN1] = []
        while offset < values.count {
            result.append(try Self.read(values, &offset))
        }
        return result
    }

    var hex: String { bytes.map { String(format: "%02X", $0) }.joined() }

    var text: String? {
        String(data: bytes, encoding: tag == 0x1e ? .utf16BigEndian : .utf8)
    }

    func date() throws -> Date {
        guard var value = text, value.hasSuffix("Z") else { throw FullyLocalTLSError.malformed }
        if tag == 0x17, value.count == 13, let year = Int(value.prefix(2)) {
            value = (year >= 50 ? "19" : "20") + value
        } else if tag != 0x18 || value.count != 15 {
            throw FullyLocalTLSError.malformed
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        formatter.isLenient = false
        guard let result = formatter.date(from: value), formatter.string(from: result) == value else {
            throw FullyLocalTLSError.malformed
        }
        return result
    }

    func name() throws -> String {
        var fields: [String] = []
        let labels = ["550403": "CN", "55040A": "O", "55040B": "OU", "550406": "C", "550408": "ST", "550407": "L"]
        for set in try children() {
            for pair in try set.children() {
                let parts = try pair.children()
                guard parts.count == 2, let value = parts[1].text else { continue }
                fields.append("\(labels[parts[0].hex] ?? parts[0].hex)=\(value)")
            }
        }
        return fields.joined(separator: ", ")
    }
}

struct FullyLocalTLSInfo {
    let subject: String
    let issuer: String
    let notBefore: Date
    let notAfter: Date
    let fingerprint: String
    let serial: String
    let version: Int
    let keyDescription: String
    let signature: String
    let domains: [String]

    var daysRemaining: Int { max(0, Int(ceil(notAfter.timeIntervalSinceNow / 86400))) }
    var isCurrent: Bool { notBefore <= Date() && Date() < notAfter }

    fileprivate init(der: Data, certificate: SecCertificate) throws {
        let outer = try TLSASN1.single(der).children()
        guard outer.count == 3 else { throw FullyLocalTLSError.malformed }
        let fields = try outer[0].children()
        let hasVersion = fields.first?.tag == 0xa0
        let i = hasVersion ? 1 : 0
        guard fields.count >= i + 6 else { throw FullyLocalTLSError.malformed }
        if hasVersion, let rawVersion = try fields[0].children().first?.bytes.first {
            version = Int(rawVersion) + 1
        } else {
            version = 1
        }
        serial = fields[i].hex
        issuer = try fields[i + 2].name()
        let validity = try fields[i + 3].children()
        guard validity.count == 2 else { throw FullyLocalTLSError.malformed }
        notBefore = try validity[0].date()
        notAfter = try validity[1].date()
        if let summary = SecCertificateCopySubjectSummary(certificate) {
            subject = summary as String
        } else {
            subject = try fields[i + 4].name()
        }
        fingerprint = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
        let algorithms = [
            "2A864886F70D01010B": "SHA-256 com RSA",
            "2A864886F70D01010C": "SHA-384 com RSA",
            "2A864886F70D01010D": "SHA-512 com RSA",
            "2A864886F70D01010A": "RSA-PSS",
            "2A8648CE3D040302": "ECDSA com SHA-256",
            "2A8648CE3D040303": "ECDSA com SHA-384",
            "2A8648CE3D040304": "ECDSA com SHA-512"
        ]
        let oid = try outer[1].children().first?.hex ?? ""
        signature = algorithms[oid] ?? "OID (DER): \(oid)"
        if let key = SecCertificateCopyKey(certificate),
           let attrs = SecKeyCopyAttributes(key) as? [String: Any] {
            let size = attrs[kSecAttrKeySizeInBits as String] as? Int ?? 0
            let type = attrs[kSecAttrKeyType as String] as? String
            let name = type == (kSecAttrKeyTypeRSA as String) ? "RSA" :
                (type == (kSecAttrKeyTypeECSECPrimeRandom as String) ? "EC" : "Desconhecido")
            keyDescription = "\(name) \(size) bits"
        } else {
            keyDescription = "Indisponível"
        }
        var names: [String] = []
        if let ext = fields.first(where: { $0.tag == 0xa3 }),
           let sequence = try ext.children().first {
            for item in try sequence.children() {
                let values = try item.children()
                if values.first?.hex == "551D11", let data = values.last, data.tag == 4 {
                    for name in try TLSASN1.single(data.bytes).children() where name.tag == 0x82 {
                        if let value = name.text { names.append(value) }
                    }
                }
            }
        }
        domains = names
    }
}

// A single atomically written record avoids mixed certificate/key generations.
struct FullyLocalTLSMaterial: Codable {
    static let host = "local-feather.lucaspedrosa.shop"
    let cert: String
    let key: String
    let commonName: String
    let installedAt: Date?

    private static func pem(_ string: String, label: String) throws -> [Data] {
        let begin = "-----BEGIN \(label)-----"
        let end = "-----END \(label)-----"
        var remainder = string[...]
        var result: [Data] = []
        while let start = remainder.range(of: begin) {
            remainder = remainder[start.upperBound...]
            guard let finish = remainder.range(of: end) else { throw FullyLocalTLSError.malformed }
            let encoded = remainder[..<finish.lowerBound].filter { !$0.isWhitespace }
            guard let der = Data(base64Encoded: String(encoded)), !der.isEmpty else {
                throw FullyLocalTLSError.malformed
            }
            result.append(der)
            remainder = remainder[finish.upperBound...]
        }
        guard !result.isEmpty else { throw FullyLocalTLSError.malformed }
        return result
    }

    private func certificates() throws -> [(Data, SecCertificate)] {
        try Self.pem(cert, label: "CERTIFICATE").map { der in
            guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
                throw FullyLocalTLSError.malformed
            }
            return (der, certificate)
        }
    }

    func information() throws -> FullyLocalTLSInfo {
        let chain = try certificates()
        return try FullyLocalTLSInfo(der: chain[0].0, certificate: chain[0].1)
    }

    func validate() throws -> FullyLocalTLSInfo {
        guard commonName == Self.host else { throw FullyLocalTLSError.wrongHost }
        let chain = try certificates()
        let leaf = chain[0].1
        let info = try FullyLocalTLSInfo(der: chain[0].0, certificate: leaf)
        guard info.isCurrent else { throw FullyLocalTLSError.invalidDates }
        guard info.domains.contains(Self.host) else { throw FullyLocalTLSError.wrongHost }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(chain.map { $0.1 } as CFArray,
                SecPolicyCreateSSL(true, Self.host as CFString), &trust) == errSecSuccess,
              let trust else { throw FullyLocalTLSError.untrusted }
        guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { throw FullyLocalTLSError.untrusted }

        // Certbot uses RSA, normally wrapped in PKCS#8. Security expects PKCS#1.
        let privateDER: Data
        if key.contains("-----BEGIN RSA PRIVATE KEY-----") {
            privateDER = try Self.pem(key, label: "RSA PRIVATE KEY")[0]
        } else {
            let wrapped = try Self.pem(key, label: "PRIVATE KEY")[0]
            let fields = try TLSASN1.single(wrapped).children()
            guard fields.count >= 3, fields[2].tag == 4,
                  try fields[1].children().first?.hex == "2A864886F70D010101" else {
                throw FullyLocalTLSError.malformed
            }
            privateDER = fields[2].bytes
        }
        guard let privateKey = SecKeyCreateWithData(privateDER as CFData, [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ] as CFDictionary, nil),
        let derived = SecKeyCopyPublicKey(privateKey),
        let expected = SecCertificateCopyKey(leaf),
        let a = SecKeyCopyExternalRepresentation(derived, nil),
        let b = SecKeyCopyExternalRepresentation(expected, nil),
        (a as Data) == (b as Data) else { throw FullyLocalTLSError.keyMismatch }
        return info
    }
}

private enum FullyLocalTLSKeychain {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.feather.lucas") + ".fully-local-tls",
         kSecAttrAccount as String: FullyLocalTLSMaterial.host]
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
    static func save(_ password: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var item = query
            for (key, value) in attributes { item[key] = value }
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return }
        }
        throw FullyLocalTLSError.keychain
    }
    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FullyLocalTLSError.keychain
        }
    }
}

@MainActor
final class FullyLocalTLSManager: ObservableObject {
    static let shared = FullyLocalTLSManager()
    static let autoKey = "Feather.fullyLocalTLS.autoRefresh"
    private static let attemptKey = "Feather.fullyLocalTLS.lastAttempt"
    @Published private(set) var info: FullyLocalTLSInfo?
    @Published private(set) var installedAt: Date?
    @Published private(set) var authenticated = false
    @Published private(set) var hasSavedPassword = false
    @Published private(set) var busy = false
    @Published private(set) var status: String?

    private init() { reload() }

    func reload() {
        let material = FileManager.default.loadFullyLocalTLS()
        authenticated = material != nil
        info = material.flatMap { try? $0.information() }
        installedAt = material?.installedAt
        hasSavedPassword = FullyLocalTLSKeychain.read() != nil
    }

    // No network call outside the renewal window, or on the installation path.
    func refreshIfNeeded() {
        reload()
        guard UserDefaults.standard.integer(forKey: "Feather.serverMethod") == 0,
              UserDefaults.standard.integer(forKey: "Feather.installationMethod") == 0,
              (UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true),
              let info, info.notAfter.timeIntervalSinceNow <= 30 * 86400,
              !busy, let password = FullyLocalTLSKeychain.read() else { return }
        if let last = UserDefaults.standard.object(forKey: Self.attemptKey) as? Date,
           Date().timeIntervalSince(last) >= 0, Date().timeIntervalSince(last) < 86400 { return }
        authenticate(password: password)
    }

    func updateManually() {
        guard let password = FullyLocalTLSKeychain.read() else {
            status = "Informe a senha uma vez para habilitar a renovação automática."
            return
        }
        authenticate(password: password)
    }

    func authenticate(password: String) {
        guard !busy, !password.isEmpty else { return }
        busy = true
        status = nil
        let before = info?.fingerprint
        UserDefaults.standard.set(Date(), forKey: Self.attemptKey)
        FR.authenticateFullyLocal(password: password) { result in
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success:
                    do {
                        try FullyLocalTLSKeychain.save(password)
                        self.reload()
                        self.status = before == self.info?.fingerprint
                            ? "O certificado local já está atualizado."
                            : "Certificado SSL atualizado."
                    } catch {
                        self.reload()
                        self.status = "Certificado disponível; não foi possível salvar a senha para renovação automática."
                    }
                case .failure(let error):
                    self.reload()
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func deauthenticate() {
        guard !busy else { return }
        do {
            try FullyLocalTLSKeychain.remove()
            try FileManager.default.removeFullyLocalTLS()
            UserDefaults.standard.removeObject(forKey: Self.attemptKey)
            status = nil
        } catch {
            status = error.localizedDescription
        }
        reload()
    }
}
