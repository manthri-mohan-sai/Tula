import CommonCrypto
import Foundation

/// Opens an .xlsx that has a password, as SBI's app gives them. The password is used here and kept nowhere.
///
/// The key comes from the password hashed many times over; the workbook inside is AES in pieces of 4096 bytes. See
/// [MS-OFFCRYPTO] 2.3.4 for both kinds: "agile", which Excel has written since 2010, and the older "standard".
nonisolated enum LockedExcel {

    static func open(info: [UInt8], package: [UInt8], password: String) throws -> Data {
        guard info.count > 8, package.count > 8 else { throw ExcelReader.Problem.damaged }
        let size = (0..<8).reduce(0) { $0 | Int(package[$1]) << (8 * min($1, 7)) }, body = Array(package[8...])
        guard size >= 0, size <= body.count else { throw ExcelReader.Problem.damaged }
        let password = Array(password.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let plain = info[0] == 4 && info[2] == 4 ? try agile(Array(info[8...]), body, password) : try standard(info, body, password)
        return Data(plain.prefix(size))
    }

    // MARK: Agile

    private static func agile(_ xml: [UInt8], _ body: [UInt8], _ password: [UInt8]) throws -> [UInt8] {
        let reader = EncryptionXML(), parser = XMLParser(data: Data(xml))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { throw ExcelReader.Problem.damaged }
        let keys = reader.key, data = reader.data
        guard let salt = bytes(keys["saltValue"]), let rounds = keys["spinCount"].flatMap({ Int($0) }), (0...10_000_000).contains(rounds), let keyBits = keys["keyBits"].flatMap({ Int($0) }), [128, 192, 256].contains(keyBits),
              let hash = Hash(keys["hashAlgorithm"]), let verifier = bytes(keys["encryptedVerifierHashInput"]), let verifierHash = bytes(keys["encryptedVerifierHashValue"]), let secret = bytes(keys["encryptedKeyValue"]),
              let dataSalt = bytes(data["saltValue"]), let dataHash = Hash(data["hashAlgorithm"]) else { throw ExcelReader.Problem.damaged }

        let base = stretched(password, salt, rounds, hash)
        func part(_ block: [UInt8], _ text: [UInt8]) throws -> [UInt8] {
            try Cipher.decrypt(text, key: fitted(hash.of(base + block), keyBits / 8, 0x36), start: salt)
        }
        let input = try part([0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79], verifier), expected = try part([0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E], verifierHash)
        guard hash.of(input) == Array(expected.prefix(hash.size)) else { throw ExcelReader.Problem.wrongPassword }
        let key = Array(try part([0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6], secret).prefix(keyBits / 8))

        var plain: [UInt8] = []
        plain.reserveCapacity(body.count)
        for (index, at) in stride(from: 0, to: body.count, by: 4096).enumerated() {
            let start = Array(dataHash.of(dataSalt + number(index)).prefix(16)), end = min(at + 4096, body.count)
            plain += try Cipher.decrypt(Array(body[at..<(at + (end - at) / 16 * 16)]), key: key, start: start)
        }
        return plain
    }

    // MARK: Standard

    private static func standard(_ info: [UInt8], _ body: [UInt8], _ password: [UInt8]) throws -> [UInt8] {
        func value(_ at: Int) -> Int { at + 4 <= info.count ? (0..<4).reduce(0) { $0 | Int(info[at + $1]) << (8 * $1) } : 0 }
        let header = 12, verifier = header + value(8), keyBits = value(header + 16)
        guard info.count >= verifier + 72, [128, 192, 256].contains(keyBits), value(verifier) == 16 else { throw ExcelReader.Problem.locked }
        let salt = Array(info[(verifier + 4)..<(verifier + 20)]), hash = Hash.sha1
        let last = hash.of(stretched(password, salt, 50_000, hash) + number(0))
        func half(_ pad: UInt8) -> [UInt8] { hash.of((0..<64).map { ($0 < last.count ? last[$0] : 0) ^ pad }) }
        let key = Array((half(0x36) + half(0x5C)).prefix(keyBits / 8))
        let input = try Cipher.decrypt(Array(info[(verifier + 20)..<(verifier + 36)]), key: key, start: nil)
        let expected = try Cipher.decrypt(Array(info[(verifier + 40)..<(verifier + 72)]), key: key, start: nil)
        guard hash.of(input) == Array(expected.prefix(20)) else { throw ExcelReader.Problem.wrongPassword }
        return try Cipher.decrypt(Array(body.prefix(body.count / 16 * 16)), key: key, start: nil)
    }

    // MARK: Parts

    /// Hashed again and again, so that guessing is slow.
    private static func stretched(_ password: [UInt8], _ salt: [UInt8], _ rounds: Int, _ hash: Hash) -> [UInt8] {
        var last = hash.of(salt + password)
        for round in 0..<rounds { last = hash.of(number(round) + last) }
        return last
    }

    private static func number(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }

    private static func fitted(_ bytes: [UInt8], _ size: Int, _ pad: UInt8) -> [UInt8] { Array((bytes + [UInt8](repeating: pad, count: max(0, size - bytes.count))).prefix(size)) }

    private static func bytes(_ text: String?) -> [UInt8]? { text.flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) } }

    enum Hash {
        case sha1, sha256, sha384, sha512

        init?(_ name: String?) {
            switch name {
            case "SHA1", "SHA-1": self = .sha1
            case "SHA256": self = .sha256
            case "SHA384": self = .sha384
            case "SHA512": self = .sha512
            default: return nil
            }
        }

        var size: Int {
            switch self {
            case .sha1: 20
            case .sha256: 32
            case .sha384: 48
            case .sha512: 64
            }
        }

        func of(_ bytes: [UInt8]) -> [UInt8] { Cipher.hash(bytes, self) }
    }
}

nonisolated private final class EncryptionXML: NSObject, XMLParserDelegate {
    var data: [String: String] = [:], key: [String: String] = [:]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "keyData" { data = attributes }
        if name == "encryptedKey", attributes["encryptedKeyValue"] != nil { key = attributes }
    }
}

// MARK: - Apple's cryptography

nonisolated enum Cipher {
    /// AES without padding, chained from `start`, or each block by itself when there is none.
    static func decrypt(_ bytes: [UInt8], key: [UInt8], start: [UInt8]?) throws -> [UInt8] {
        var plain = [UInt8](repeating: 0, count: bytes.count), written = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(start == nil ? kCCOptionECBMode : 0), key, key.count, start.map { Array($0.prefix(16)) }, bytes, bytes.count, &plain, plain.count, &written)
        guard status == kCCSuccess else { throw ExcelReader.Problem.damaged }
        return plain
    }

    static func hash(_ bytes: [UInt8], _ kind: LockedExcel.Hash) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: kind.size)
        let count = CC_LONG(bytes.count)
        switch kind {
        case .sha1: CC_SHA1(bytes, count, &digest)
        case .sha256: CC_SHA256(bytes, count, &digest)
        case .sha384: CC_SHA384(bytes, count, &digest)
        case .sha512: CC_SHA512(bytes, count, &digest)
        }
        return digest
    }
}
