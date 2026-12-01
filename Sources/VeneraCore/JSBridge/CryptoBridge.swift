import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(Security)
import Security
#endif
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// Supported hash algorithms for `Convert.md5/sha1/sha256/sha512/hmac`.
public enum CryptoHashAlgorithm: String, Sendable {
    case md5
    case sha1
    case sha256
    case sha512
}

/// Supported AES block/stream cipher modes matching Venera's `Convert.*Aes*` contract.
public enum AESCipherMode: String, Sendable {
    case ecb = "aes-ecb"
    case cbc = "aes-cbc"
    case cfb = "aes-cfb"
    case ofb = "aes-ofb"
}

/// Errors thrown by `CryptoBridge` during encoding, hashing, or decryption.
public enum CryptoBridgeError: Error, LocalizedError, Sendable, Equatable {
    case invalidUTF8Data
    case unsupportedGBKEncoding
    case invalidBase64String
    case invalidKeyLength(Int)
    case invalidIVLength(Int)
    case invalidInputBlockLength(Int)
    case cryptoFailed(String)
    case invalidRSAPrivateKey(String)
    case unsupportedPlatform(String)

    public var errorDescription: String? {
        switch self {
        case .invalidUTF8Data:
            return "Invalid UTF-8 byte sequence."
        case .unsupportedGBKEncoding:
            return "GBK/GB18030 text encoding is not available on this platform."
        case .invalidBase64String:
            return "Invalid Base64 string."
        case .invalidKeyLength(let length):
            return "Invalid AES key length: \(length) bytes (expected 16, 24, or 32)."
        case .invalidIVLength(let length):
            return "Invalid AES IV length: \(length) bytes (expected 16)."
        case .invalidInputBlockLength(let length):
            return "AES block input length (\(length)) must be a multiple of 16 bytes."
        case .cryptoFailed(let detail):
            return "Cryptography operation failed: \(detail)"
        case .invalidRSAPrivateKey(let detail):
            return "Invalid RSA private key: \(detail)"
        case .unsupportedPlatform(let feature):
            return "\(feature) requires Apple cryptographic frameworks."
        }
    }
}

/// Native cryptography and text-encoding backend powering `Convert.*` in `Resources/init.js`.
public enum CryptoBridge {
    // MARK: - Text Encodings & Hex / Base64

    public static func encodeUTF8(_ string: String) -> Data {
        Data(string.utf8)
    }

    public static func decodeUTF8(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    public static func encodeGBK(_ string: String) throws -> Data {
        #if canImport(CoreFoundation) && !os(Linux)
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        let encoding = String.Encoding(rawValue: nsEncoding)
        guard let data = string.data(using: encoding, allowLossyConversion: true) else {
            throw CryptoBridgeError.unsupportedGBKEncoding
        }
        return data
        #else
        throw CryptoBridgeError.unsupportedGBKEncoding
        #endif
    }

    public static func decodeGBK(_ data: Data) throws -> String {
        #if canImport(CoreFoundation) && !os(Linux)
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        let encoding = String.Encoding(rawValue: nsEncoding)
        guard let text = String(data: data, encoding: encoding) else {
            throw CryptoBridgeError.unsupportedGBKEncoding
        }
        return text
        #else
        throw CryptoBridgeError.unsupportedGBKEncoding
        #endif
    }

    public static func encodeBase64(_ data: Data) -> String {
        data.base64EncodedString()
    }

    public static func decodeBase64(_ string: String) throws -> Data {
        var sanitized = string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = sanitized.count % 4
        if remainder > 0 {
            sanitized.append(String(repeating: "=", count: 4 - remainder))
        }
        guard let data = Data(base64Encoded: sanitized, options: .ignoreUnknownCharacters) else {
            throw CryptoBridgeError.invalidBase64String
        }
        return data
    }

    public static func hexEncode(_ data: Data) -> String {
        let alphabet = Array("0123456789abcdef".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(data.count * 2)
        for byte in data {
            bytes.append(alphabet[Int(byte >> 4)])
            bytes.append(alphabet[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func hexDecode(_ hex: String) -> Data? {
        let chars = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard chars.count.isMultiple(of: 2) else { return nil }
        var result = Data(capacity: chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = hexNibble(chars[index]),
                  let lo = hexNibble(chars[index + 1]) else {
                return nil
            }
            result.append((hi << 4) | lo)
            index += 2
        }
        return result
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    // MARK: - Digests & HMAC

    public static func digest(_ data: Data, algorithm: CryptoHashAlgorithm) throws -> Data {
        #if canImport(CryptoKit)
        switch algorithm {
        case .md5:
            return Data(Insecure.MD5.hash(data: data))
        case .sha1:
            return Data(Insecure.SHA1.hash(data: data))
        case .sha256:
            return Data(SHA256.hash(data: data))
        case .sha512:
            return Data(SHA512.hash(data: data))
        }
        #elseif canImport(CommonCrypto)
        return commonCryptoDigest(data, algorithm: algorithm)
        #else
        throw CryptoBridgeError.unsupportedPlatform("Hash \(algorithm.rawValue)")
        #endif
    }

    public static func hmac(key: Data, data: Data, algorithm: CryptoHashAlgorithm) throws -> Data {
        #if canImport(CryptoKit)
        let symmetricKey = SymmetricKey(data: key)
        switch algorithm {
        case .md5:
            return Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: symmetricKey))
        case .sha1:
            return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: symmetricKey))
        case .sha256:
            return Data(HMAC<SHA256>.authenticationCode(for: data, using: symmetricKey))
        case .sha512:
            return Data(HMAC<SHA512>.authenticationCode(for: data, using: symmetricKey))
        }
        #elseif canImport(CommonCrypto)
        return commonCryptoHMAC(key: key, data: data, algorithm: algorithm)
        #else
        throw CryptoBridgeError.unsupportedPlatform("HMAC \(algorithm.rawValue)")
        #endif
    }

    public static func hmacHexString(key: Data, data: Data, algorithm: CryptoHashAlgorithm) throws -> String {
        hexEncode(try hmac(key: key, data: data, algorithm: algorithm))
    }

    // MARK: - AES (ECB / CBC / CFB / OFB, unpadded matching Venera pointycastle)

    public static func aesCrypt(
        data: Data,
        key: Data,
        iv: Data? = nil,
        mode: AESCipherMode,
        blockSize: Int? = nil,
        encrypt: Bool
    ) throws -> Data {
        guard [16, 24, 32].contains(key.count) else {
            throw CryptoBridgeError.invalidKeyLength(key.count)
        }
        if mode == .ecb || mode == .cbc {
            guard data.count.isMultiple(of: 16) else {
                throw CryptoBridgeError.invalidInputBlockLength(data.count)
            }
        }
        if data.isEmpty {
            return Data()
        }

        let resolvedIV: Data
        if mode == .ecb {
            resolvedIV = Data()
        } else if let iv {
            guard iv.count == 16 else {
                throw CryptoBridgeError.invalidIVLength(iv.count)
            }
            resolvedIV = iv
        } else {
            resolvedIV = Data(repeating: 0, count: 16)
        }

        #if canImport(CommonCrypto)
        let ccMode: CCMode
        switch mode {
        case .ecb:
            ccMode = CCMode(kCCModeECB)
        case .cbc:
            ccMode = CCMode(kCCModeCBC)
        case .cfb:
            if blockSize == 1 || blockSize == 8 {
                ccMode = CCMode(kCCModeCFB8)
            } else {
                ccMode = CCMode(kCCModeCFB)
            }
        case .ofb:
            ccMode = CCMode(kCCModeOFB)
        }

        let operation = CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)
        var cryptor: CCCryptorRef?
        let createStatus = key.withUnsafeBytes { keyBytes in
            resolvedIV.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    operation,
                    ccMode,
                    CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding),
                    mode == .ecb ? nil : ivBytes.baseAddress,
                    keyBytes.baseAddress,
                    key.count,
                    nil,
                    0,
                    0,
                    0,
                    &cryptor
                )
            }
        }
        guard createStatus == kCCSuccess, let cryptor else {
            throw CryptoBridgeError.cryptoFailed("CCCryptorCreateWithMode failed with status \(createStatus)")
        }
        defer { CCCryptorRelease(cryptor) }

        var output = Data(count: data.count + kCCBlockSizeAES128)
        var outMoved: Int = 0
        let updateStatus = data.withUnsafeBytes { inBytes in
            output.withUnsafeMutableBytes { outBytes in
                CCCryptorUpdate(
                    cryptor,
                    inBytes.baseAddress,
                    data.count,
                    outBytes.baseAddress,
                    outBytes.count,
                    &outMoved
                )
            }
        }
        guard updateStatus == kCCSuccess else {
            throw CryptoBridgeError.cryptoFailed("CCCryptorUpdate failed with status \(updateStatus)")
        }

        var finalMoved: Int = 0
        let finalStatus = output.withUnsafeMutableBytes { outBytes in
            CCCryptorFinal(
                cryptor,
                outBytes.baseAddress?.advanced(by: outMoved),
                outBytes.count - outMoved,
                &finalMoved
            )
        }
        guard finalStatus == kCCSuccess else {
            throw CryptoBridgeError.cryptoFailed("CCCryptorFinal failed with status \(finalStatus)")
        }
        output.count = outMoved + finalMoved
        return output
        #else
        throw CryptoBridgeError.unsupportedPlatform("AES-\(mode.rawValue)")
        #endif
    }

    // MARK: - RSA PKCS#1 Decryption

    /// Extracts PKCS#1 `RSAPrivateKey` DER bytes from either a raw PKCS#1 or PKCS#8 private key
    /// (Base64 or PEM-armored), matching Venera's `_parsePrivateKey`.
    public static func extractRSAPrivateKeyPKCS1DER(from keyString: String) throws -> Data {
        let stripped = keyString
            .replacingOccurrences(of: "-----BEGIN PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PRIVATE KEY-----", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let der = try decodeBase64(stripped)
        return try unwrapPKCS8IfNeeded(der)
    }

    /// Decrypts RSA ciphertext in block-sized chunks using PKCS#1 v1.5 padding.
    public static func decryptRSA(cipherData: Data, privateKeyString: String) throws -> Data {
        let pkcs1DER = try extractRSAPrivateKeyPKCS1DER(from: privateKeyString)
        #if canImport(Security) && !os(Linux)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(pkcs1DER as CFData, attributes as CFDictionary, &error) else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "SecKeyCreateWithData failed"
            throw CryptoBridgeError.invalidRSAPrivateKey(reason)
        }

        let blockSize = SecKeyGetBlockSize(secKey)
        guard blockSize > 0 else {
            throw CryptoBridgeError.invalidRSAPrivateKey("Invalid RSA key block size")
        }

        var decrypted = Data()
        var offset = 0
        while offset < cipherData.count {
            let chunkEnd = min(offset + blockSize, cipherData.count)
            let chunk = cipherData.subdata(in: offset..<chunkEnd)
            var decryptError: Unmanaged<CFError>?
            guard let plainChunk = SecKeyCreateDecryptedData(
                secKey,
                .rsaEncryptionPKCS1,
                chunk as CFData,
                &decryptError
            ) as Data? else {
                let reason = decryptError?.takeRetainedValue().localizedDescription ?? "RSA decryption failed"
                throw CryptoBridgeError.cryptoFailed(reason)
            }
            decrypted.append(plainChunk)
            offset = chunkEnd
        }
        return decrypted
        #else
        _ = pkcs1DER
        throw CryptoBridgeError.unsupportedPlatform("RSA decryption")
        #endif
    }

    // MARK: - Minimal ASN.1 DER Unwrapper for PKCS#8 -> PKCS#1

    private struct DERElement {
        let tag: UInt8
        let valueRange: Range<Int>
        let nextOffset: Int
    }

    private static func unwrapPKCS8IfNeeded(_ der: Data) throws -> Data {
        let top = try parseDERElement(in: der, at: 0)
        guard top.tag == 0x30 else {
            throw CryptoBridgeError.invalidRSAPrivateKey("Expected top-level ASN.1 SEQUENCE")
        }

        var elements: [DERElement] = []
        var cursor = top.valueRange.lowerBound
        while cursor < top.valueRange.upperBound {
            let element = try parseDERElement(in: der, at: cursor)
            elements.append(element)
            cursor = element.nextOffset
        }

        // PKCS#8 PrivateKeyInfo: SEQUENCE { INTEGER version, SEQUENCE algId, OCTET STRING privateKey, ... }
        if elements.count >= 3,
           elements[0].tag == 0x02,
           elements[1].tag == 0x30,
           elements[2].tag == 0x04 {
            return der.subdata(in: elements[2].valueRange)
        }

        // Already PKCS#1 RSAPrivateKey SEQUENCE { version, modulus, ... }
        if elements.count >= 6, elements[0].tag == 0x02, elements[1].tag == 0x02 {
            return der
        }

        throw CryptoBridgeError.invalidRSAPrivateKey("Unrecognized ASN.1 private key structure")
    }

    private static func parseDERElement(in data: Data, at offset: Int) throws -> DERElement {
        guard offset < data.count else {
            throw CryptoBridgeError.invalidRSAPrivateKey("Truncated ASN.1 DER data")
        }
        let tag = data[offset]
        var cursor = offset + 1
        guard cursor < data.count else {
            throw CryptoBridgeError.invalidRSAPrivateKey("Truncated ASN.1 DER length")
        }

        let lengthByte = data[cursor]
        cursor += 1

        let contentLength: Int
        if (lengthByte & 0x80) == 0 {
            contentLength = Int(lengthByte)
        } else {
            let byteCount = Int(lengthByte & 0x7F)
            guard byteCount > 0, byteCount <= 4, cursor + byteCount <= data.count else {
                throw CryptoBridgeError.invalidRSAPrivateKey("Invalid ASN.1 DER length octets")
            }
            var accumulated = 0
            for _ in 0..<byteCount {
                accumulated = (accumulated << 8) | Int(data[cursor])
                cursor += 1
            }
            contentLength = accumulated
        }

        let end = cursor + contentLength
        guard end <= data.count else {
            throw CryptoBridgeError.invalidRSAPrivateKey("ASN.1 DER element exceeds buffer bounds")
        }
        return DERElement(tag: tag, valueRange: cursor..<end, nextOffset: end)
    }

    #if canImport(CommonCrypto)
    private static func commonCryptoDigest(_ data: Data, algorithm: CryptoHashAlgorithm) -> Data {
        switch algorithm {
        case .md5:
            var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
            return Data(digest)
        case .sha1:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest) }
            return Data(digest)
        case .sha256:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
            return Data(digest)
        case .sha512:
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA512($0.baseAddress, CC_LONG(data.count), &digest) }
            return Data(digest)
        }
    }

    private static func commonCryptoHMAC(key: Data, data: Data, algorithm: CryptoHashAlgorithm) -> Data {
        let ccAlg: CCHmacAlgorithm
        let length: Int
        switch algorithm {
        case .md5:
            ccAlg = CCHmacAlgorithm(kCCHmacAlgMD5)
            length = Int(CC_MD5_DIGEST_LENGTH)
        case .sha1:
            ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA1)
            length = Int(CC_SHA1_DIGEST_LENGTH)
        case .sha256:
            ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA256)
            length = Int(CC_SHA256_DIGEST_LENGTH)
        case .sha512:
            ccAlg = CCHmacAlgorithm(kCCHmacAlgSHA512)
            length = Int(CC_SHA512_DIGEST_LENGTH)
        }
        var mac = [UInt8](repeating: 0, count: length)
        key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(ccAlg, keyBytes.baseAddress, key.count, dataBytes.baseAddress, data.count, &mac)
            }
        }
        return Data(mac)
    }
    #endif
}
