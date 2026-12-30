import Foundation
import CryptoKit
import CommonCrypto
import Compression

// JS 核心经 Native 桥调用的底层原语（接口形状与上游约定一致，
// 实现为本插件自写）：随机数、摘要、AES、gzip。
enum NativeCrypto {
    static func random(_ count: Int) -> Data {
        let n = max(0, min(count, 4096))
        var bytes = [UInt8](repeating: 0, count: n)
        if n > 0 {
            _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        }
        return Data(bytes)
    }

    static func digest(algorithm: String, data: Data) throws -> Data {
        switch algorithm.lowercased() {
        case "md5":
            return Data(Insecure.MD5.hash(data: data))
        case "sha1":
            return Data(Insecure.SHA1.hash(data: data))
        case "sha256":
            return Data(SHA256.hash(data: data))
        case "sha512":
            return Data(SHA512.hash(data: data))
        default:
            throw HongGuoError.message("不支持的摘要算法 \(algorithm)")
        }
    }

    /// algorithm 形如 aes-128-ecb / aes-128-cbc（JS 核心只用这两种）。
    static func crypt(decrypt: Bool, algorithm: String, key: Data, iv: Data,
                      padding: Bool, data: Data) throws -> Data {
        let name = algorithm.lowercased()
        var options: CCOptions = padding ? CCOptions(kCCOptionPKCS7Padding) : 0
        if name.hasSuffix("-ecb") {
            options |= CCOptions(kCCOptionECBMode)
        } else if !name.hasSuffix("-cbc") {
            throw HongGuoError.message("不支持的加密算法 \(algorithm)")
        }
        guard [16, 24, 32].contains(key.count) else {
            throw HongGuoError.message("AES 密钥长度无效")
        }
        var output = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let capacity = output.count
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(decrypt ? kCCDecrypt : kCCEncrypt),
                                CCAlgorithm(kCCAlgorithmAES), options,
                                keyBytes.baseAddress, key.count,
                                iv.isEmpty ? nil : ivBytes.baseAddress,
                                input.baseAddress, data.count,
                                out.baseAddress, capacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw HongGuoError.message("AES 运算失败（\(status)）")
        }
        return output.prefix(moved)
    }

    // MARK: - gzip（10 字节头 + raw deflate + CRC32 + 原长）

    static func gzip(_ data: Data) throws -> Data {
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xff])
        out.append(try deflate(data, encode: true, limit: Int.max))
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        out.append(Data(bytes: &crc, count: 4))
        out.append(Data(bytes: &size, count: 4))
        return out
    }

    static func gunzip(_ data: Data, limit: Int) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else {
            throw HongGuoError.message("gzip 数据无效")
        }
        let flags = bytes[3]
        var pos = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard pos + 2 <= bytes.count else { throw HongGuoError.message("gzip 头无效") }
            pos += 2 + Int(bytes[pos]) + (Int(bytes[pos + 1]) << 8)
        }
        if flags & 0x08 != 0 { // FNAME
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while pos < bytes.count, bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if flags & 0x02 != 0 { pos += 2 } // FHCRC
        guard pos >= 10, pos < bytes.count - 8 else {
            throw HongGuoError.message("gzip 头无效")
        }
        return try deflate(Data(bytes[pos..<(bytes.count - 8)]), encode: false, limit: limit)
    }

    private static func deflate(_ input: Data, encode: Bool, limit: Int) throws -> Data {
        let chunkSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: 0,
                                        src_ptr: buffer, src_size: 0, state: nil)
        let operation = encode ? COMPRESSION_STREAM_ENCODE : COMPRESSION_STREAM_DECODE
        guard compression_stream_init(&stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw HongGuoError.message("压缩初始化失败")
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        var finished = false
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            if let base = raw.bindMemory(to: UInt8.self).baseAddress {
                stream.src_ptr = base
            }
            stream.src_size = input.count
            while !finished {
                stream.dst_ptr = buffer
                stream.dst_size = chunkSize
                let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                let status = compression_stream_process(&stream, flags)
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
                if output.count > limit {
                    throw HongGuoError.message("解压数据过大")
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    finished = true
                case COMPRESSION_STATUS_OK:
                    if produced == 0, stream.src_size == 0 {
                        finished = true
                    }
                default:
                    throw HongGuoError.message("压缩数据损坏")
                }
            }
        }
        return output
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

extension Data {
    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let value = UInt8(String(bytes: chars[index..<(index + 2)], encoding: .ascii) ?? "",
                                    radix: 16) else { return nil }
            bytes.append(value)
            index += 2
        }
        self.init(bytes)
    }
}
