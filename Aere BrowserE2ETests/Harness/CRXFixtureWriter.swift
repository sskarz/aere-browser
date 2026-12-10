import CryptoKit
import Foundation
import Security
import XCTest

/// (M15b) Builds CRX3 files by hand for the signature tests: in-memory keys only (CryptoKit P-256, and RSA from
/// `SecKeyCreateRandomKey` without `kSecAttrIsPermanent`, so nothing reaches a keychain), the protobuf header
/// written field by field, and options to leave the signature out, sign with the wrong key or change the archive
/// after signing. Nothing is downloaded.
enum CRXFixtureWriter {
    enum Key {
        case ecdsa(P256.Signing.PrivateKey)
        case rsa(SecKey)

        static func newECDSA() -> Key { .ecdsa(P256.Signing.PrivateKey()) }

        static func newRSA() throws -> Key {
            let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                                               kSecAttrIsPermanent: false]
            var error: Unmanaged<CFError>?
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
                throw error!.takeRetainedValue() as Error
            }
            return .rsa(key)
        }

        /// DER SubjectPublicKeyInfo.
        var publicKeySPKI: Data {
            switch self {
            case .ecdsa(let key):
                return key.publicKey.derRepresentation
            case .rsa(let key):
                let pkcs1 = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
                let algorithm = der(0x30, Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]))
                return der(0x30, algorithm + der(0x03, Data([0]) + pkcs1))
            }
        }

        var isRSA: Bool {
            if case .rsa = self { return true }
            return false
        }

        func sign(_ message: Data) -> Data {
            switch self {
            case .ecdsa(let key):
                return try! key.signature(for: message).derRepresentation
            case .rsa(let key):
                return SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil)! as Data
            }
        }

        /// The extension id Chrome derives from the key.
        var extensionID: String {
            let hash = Data(SHA256.hash(data: publicKeySPKI).prefix(16))
            let alphabet = Array("abcdefghijklmnop")
            return String(hash.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 0x0F)]] })
        }
    }

    /// A CRX3 of `zip`. `signers` each add a proof; `idKey` (default: the first signer) gives the crx_id;
    /// `tamper` flips the archive's last byte after signing; `omitSignedData` leaves out signed_header_data.
    static func make(zip: Data, signers: [Key], idKey: Key? = nil, tamper: Bool = false,
                     omitSignedData: Bool = false) -> Data {
        let idSource = idKey ?? signers.first
        let crxID = idSource.map { Data(SHA256.hash(data: $0.publicKeySPKI).prefix(16)) } ?? Data(repeating: 0, count: 16)
        let signedData = field(1, crxID)
        var message = Data("CRX3 SignedData".utf8) + Data([0])
        withUnsafeBytes(of: UInt32(signedData.count).littleEndian) { message.append(contentsOf: $0) }
        message.append(signedData)
        message.append(zip)
        var header = Data()
        for signer in signers {
            let proof = field(1, signer.publicKeySPKI) + field(2, signer.sign(message))
            header.append(field(signer.isRSA ? 2 : 3, proof))
        }
        if !omitSignedData { header.append(field(10000, signedData)) }
        var archive = zip
        if tamper, let last = archive.indices.last { archive[last] ^= 0xFF }
        var data = Data("Cr24".utf8)
        for value in [UInt32(3), UInt32(header.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data + header + archive
    }

    /// A CRX2-style file (Chrome no longer accepts these; neither does Aere).
    static func makeCRX2(zip: Data) -> Data {
        var data = Data("Cr24".utf8)
        for value in [UInt32(2), UInt32(4), UInt32(4)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data + Data([1, 2, 3, 4]) + Data([5, 6, 7, 8]) + zip
    }

    // MARK: Encoding

    static func varint(_ value: UInt64) -> Data {
        var value = value
        var bytes = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return bytes
    }

    /// A length-delimited protobuf field.
    static func field(_ number: UInt64, _ payload: Data) -> Data {
        varint(number << 3 | 2) + varint(UInt64(payload.count)) + payload
    }

    static func der(_ tag: UInt8, _ content: Data) -> Data {
        var data = Data([tag])
        if content.count < 0x80 {
            data.append(UInt8(content.count))
        } else {
            var length = content.count
            var bytes: [UInt8] = []
            while length > 0 {
                bytes.insert(UInt8(length & 0xFF), at: 0)
                length >>= 8
            }
            data.append(0x80 | UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        return data + content
    }
}
