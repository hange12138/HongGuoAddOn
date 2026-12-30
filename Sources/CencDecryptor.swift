import Foundation
import CommonCrypto

// CENC 加密 MP4（AES-CTR、整样本加密、每样本 8 字节 IV）→ 明文 MP4。
// 薄版走整集下载后解密（短剧一集 1~3 分钟，体积可控），不做边下边播，
// 因此不需要 Rust 本地解密流。实现按 ISO-BMFF 盒子结构自写：
//  1) 按 stsz/stsc/stco(+co64) 定位每样本，用 senc 里的 IV 逐样本解密；
//  2) 重建 moov：删加密相关盒子，encv/enca 还原成原始编码类型；
//  3) moov 变短时修正其后样本的绝对偏移（stco/co64）。
enum CencDecryptor {
    static let maxBytes = 512 * 1024 * 1024

    private static let containerTypes: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "edts", "dinf", "udta",
    ]
    private static let encryptionBoxes: Set<String> = [
        "senc", "saio", "saiz", "sgpd", "sbgp",
    ]

    private final class Box {
        let type: String
        let offset: Int
        let size: Int
        let headerSize: Int
        var children: [Box]?

        init(type: String, offset: Int, size: Int, headerSize: Int, children: [Box]?) {
            self.type = type
            self.offset = offset
            self.size = size
            self.headerSize = headerSize
            self.children = children
        }

        func cloned() -> Box {
            Box(type: type, offset: offset, size: size, headerSize: headerSize,
                children: children?.map { $0.cloned() })
        }
    }

    static func decrypt(_ input: Data, keyHex: String) throws -> Data {
        guard let key = Data(hexString: keyHex), key.count == 16 else {
            throw HongGuoError.message("视频密钥无效")
        }
        guard input.count >= 16, input.count <= maxBytes else {
            throw HongGuoError.message("视频大小不受支持")
        }
        var bytes = [UInt8](input)
        let total = bytes.count
        let topLevel = parseBoxes(bytes, from: 0, to: total)
        guard let moov = topLevel.first(where: { $0.type == "moov" }) else {
            throw HongGuoError.message("视频缺少 moov，无法解密")
        }

        try decryptSamples(&bytes, topLevel: topLevel, key: key)
        let rebuiltMoov = try rebuildMoov(bytes: &bytes, moov: moov)

        var output = Data(capacity: total)
        for box in topLevel {
            if box.type == "moov" {
                output.append(contentsOf: rebuiltMoov)
            } else {
                output.append(contentsOf: bytes[box.offset..<(box.offset + box.size)])
            }
        }
        // 顶层盒子没覆盖到的尾部字节原样保留（理论上不应出现）。
        if let last = topLevel.last, last.offset + last.size < total {
            output.append(contentsOf: bytes[(last.offset + last.size)..<total])
        }
        return output
    }

    // MARK: - 逐样本解密

    private static func decryptSamples(_ bytes: inout [UInt8], topLevel: [Box], key: Data) throws {
        let total = bytes.count
        for stbl in allBoxes(topLevel).filter({ $0.type == "stbl" }) {
            let kids = stbl.children ?? []
            guard let stsz = kids.first(where: { $0.type == "stsz" }),
                  let stsc = kids.first(where: { $0.type == "stsc" }) else { continue }
            let stco = kids.first(where: { $0.type == "stco" })
            let co64 = kids.first(where: { $0.type == "co64" })
            guard stco != nil || co64 != nil else { continue }
            guard let senc = kids.first(where: { $0.type == "senc" }) else { continue }

            // stsz: version/flags(4) sample_size(4) sample_count(4) [每样本大小]
            let uniformSize = Int(read32(bytes, stsz.offset + 12))
            let sampleCount = Int(read32(bytes, stsz.offset + 16))
            guard sampleCount <= 1_000_000,
                  uniformSize != 0 || stsz.offset + 20 + sampleCount * 4 <= total else {
                throw HongGuoError.message("视频采样表无效")
            }
            let sampleSizes: [Int] = uniformSize != 0
                ? Array(repeating: uniformSize, count: sampleCount)
                : (0..<sampleCount).map { Int(read32(bytes, stsz.offset + 20 + $0 * 4)) }

            // stco/co64: version/flags(4) entry_count(4) [每 chunk 偏移]
            let chunkOffsets: [Int]
            if let stco {
                let count = Int(read32(bytes, stco.offset + 12))
                guard count <= 1_000_000, stco.offset + 16 + count * 4 <= total else {
                    throw HongGuoError.message("视频块表无效")
                }
                chunkOffsets = (0..<count).map { Int(read32(bytes, stco.offset + 16 + $0 * 4)) }
            } else if let co64 {
                let count = Int(read32(bytes, co64.offset + 12))
                guard count <= 1_000_000, co64.offset + 16 + count * 8 <= total else {
                    throw HongGuoError.message("视频块表无效")
                }
                chunkOffsets = (0..<count).map { Int(read64(bytes, co64.offset + 16 + $0 * 8)) }
            } else {
                chunkOffsets = []
            }

            // stsc: version/flags(4) entry_count(4) [first_chunk, samples_per_chunk, ...]
            let stscCount = Int(read32(bytes, stsc.offset + 12))
            guard stscCount <= 1_000_000, stsc.offset + 16 + stscCount * 12 <= total else {
                throw HongGuoError.message("视频块映射无效")
            }
            var samplesPerChunk = [Int](repeating: 1, count: chunkOffsets.count)
            for entryIndex in 0..<stscCount {
                let firstChunk = Int(read32(bytes, stsc.offset + 16 + entryIndex * 12))
                let perChunk = Int(read32(bytes, stsc.offset + 20 + entryIndex * 12))
                let nextFirst = entryIndex + 1 < stscCount
                    ? Int(read32(bytes, stsc.offset + 16 + (entryIndex + 1) * 12))
                    : chunkOffsets.count + 1
                var chunk = firstChunk - 1
                while chunk < nextFirst - 1 {
                    if chunk >= 0, chunk < samplesPerChunk.count {
                        samplesPerChunk[chunk] = perChunk
                    }
                    chunk += 1
                }
            }

            // senc: version/flags(4) sample_count(4) [每样本 8 字节 IV]
            // 带子样本加密（flags 含 0x000002）的格式薄版不支持，明确报错
            // 而不是解出一集花屏。
            let sencFlags = read32(bytes, senc.offset + 8) & 0x00FF_FFFF
            let sencCount = Int(read32(bytes, senc.offset + 12))
            guard sencFlags & 0x2 == 0,
                  senc.offset + 16 + sencCount * 8 <= total else {
                throw HongGuoError.message("视频加密格式不受支持")
            }
            let ivOffsets = (0..<sencCount).map { senc.offset + 16 + $0 * 8 }

            var sampleIndex = 0
            for (chunkIndex, chunkOffset) in chunkOffsets.enumerated() {
                var offset = chunkOffset
                for _ in 0..<samplesPerChunk[chunkIndex] {
                    guard sampleIndex < sampleCount else { break }
                    let size = sampleSizes[sampleIndex]
                    if size > 0, offset >= 0, offset + size <= total,
                       sampleIndex < ivOffsets.count {
                        try aesCTR(&bytes, offset: offset, count: size,
                                   key: key, ivOffset: ivOffsets[sampleIndex])
                    }
                    offset += size
                    sampleIndex += 1
                }
            }
        }
    }

    /// AES-128-CTR（大端计数器）：IV = 8 字节 nonce + 8 字节块计数（从 0）。
    private static func aesCTR(_ bytes: inout [UInt8], offset: Int, count: Int,
                               key: Data, ivOffset: Int) throws {
        var iv = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { iv[i] = bytes[ivOffset + i] }
        var cryptor: CCCryptorRef?
        let created: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR),
                                    CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                    iv, keyBytes.baseAddress, key.count,
                                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
        }
        guard created == kCCSuccess, let cryptor else {
            throw HongGuoError.message("解密器初始化失败")
        }
        defer { CCCryptorRelease(cryptor) }
        var moved = 0
        let status: CCCryptorStatus = bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return CCCryptorStatus(kCCParamError) }
            let pointer = base + offset
            return CCCryptorUpdate(cryptor, pointer, count, pointer, count, &moved)
        }
        guard status == kCCSuccess, moved == count else {
            throw HongGuoError.message("视频样本解密失败")
        }
    }

    // MARK: - moov 重建

    private static func rebuildMoov(bytes: inout [UInt8], moov: Box) throws -> [UInt8] {
        func pruned(_ box: Box) -> Box {
            if let kids = box.children {
                box.children = kids.filter { !encryptionBoxes.contains($0.type) }.map(pruned)
            }
            return box
        }
        let tree = pruned(moov.cloned())

        // stsd 里的 encv/enca 条目还原为原始编码，删 sinf 子盒。
        var stsdPatches: [Int: [UInt8]] = [:]
        for stsd in allBoxes([tree]).filter({ $0.type == "stsd" }) {
            stsdPatches[stsd.offset] = try rebuildSampleDescription(bytes: bytes, stsd: stsd)
        }

        func serialize(_ box: Box, source: [UInt8]) -> [UInt8] {
            guard let kids = box.children else {
                if let patch = stsdPatches[box.offset] { return patch }
                return Array(source[box.offset..<(box.offset + box.size)])
            }
            var body: [UInt8] = []
            for kid in kids { body.append(contentsOf: serialize(kid, source: source)) }
            var header = Array(source[box.offset..<(box.offset + box.headerSize)])
            if box.headerSize == 8 {
                write32(&header, 0, UInt32(8 + body.count))
            } else {
                write32(&header, 0, 1)
                write64(&header, 8, UInt64(16 + body.count))
            }
            return header + body
        }

        // 先算新 moov 长度，moov 之后的样本偏移整体前移 delta。
        let newSize = serialize(tree, source: bytes).count
        let delta = moov.size - newSize
        if delta != 0 {
            let moovEnd = moov.offset + moov.size
            for box in allBoxes([tree]) where box.type == "stco" || box.type == "co64" {
                let count = Int(read32(bytes, box.offset + 12))
                for i in 0..<count {
                    if box.type == "stco" {
                        let at = box.offset + 16 + i * 4
                        let value = Int(read32(bytes, at))
                        if value >= moovEnd {
                            write32(&bytes, at, UInt32(value - delta))
                        }
                    } else {
                        let at = box.offset + 16 + i * 8
                        let value = Int(read64(bytes, at))
                        if value >= moovEnd {
                            write64(&bytes, at, UInt64(value - delta))
                        }
                    }
                }
            }
        }
        return serialize(tree, source: bytes)
    }

    private static func rebuildSampleDescription(bytes: [UInt8], stsd: Box) throws -> [UInt8] {
        // stsd: size(4) type(4) version/flags(4) entry_count(4) [条目...]
        let entryCount = Int(read32(bytes, stsd.offset + 12))
        var cursor = stsd.offset + 16
        var entries: [[UInt8]] = []
        for _ in 0..<entryCount {
            guard cursor + 8 <= bytes.count else {
                throw HongGuoError.message("视频描述无效")
            }
            let entrySize = Int(read32(bytes, cursor))
            let entryType = fourCC(bytes, cursor + 4)
            guard entrySize >= 8, cursor + entrySize <= bytes.count else {
                throw HongGuoError.message("视频描述无效")
            }
            if entryType == "encv" || entryType == "enca" {
                // VisualSampleEntry 头 78 字节 / AudioSampleEntry 头 28 字节，
                // 其后是子盒（sinf + 编码配置盒 avcC/hvcC 等）。
                let entryHeader = entryType == "encv" ? 78 : 28
                guard 8 + entryHeader <= entrySize else {
                    throw HongGuoError.message("视频描述无效")
                }
                let kids = parseBoxes(bytes, from: cursor + 8 + entryHeader,
                                      to: cursor + entrySize)
                var originalType = "mp4a"
                if entryType == "encv" {
                    var declared: String?
                    if let sinf = kids.first(where: { $0.type == "sinf" }) {
                        let sinfKids = parseBoxes(bytes, from: sinf.offset + sinf.headerSize,
                                                  to: sinf.offset + sinf.size)
                        if let frma = sinfKids.first(where: { $0.type == "frma" }),
                           frma.size == frma.headerSize + 4 {
                            declared = fourCC(bytes, frma.offset + frma.headerSize)
                        }
                    }
                    let hasAVC = kids.contains { $0.type == "avcC" }
                    let hasHEVC = kids.contains { $0.type == "hvcC" }
                    let resolved = declared ?? (hasAVC && !hasHEVC ? "avc1"
                                                : hasHEVC && !hasAVC ? "hvc1" : "")
                    guard ["avc1", "avc3", "hvc1", "hev1"].contains(resolved) else {
                        throw HongGuoError.message("无法确定加密视频的原始编码")
                    }
                    originalType = resolved
                }
                var entry = [UInt8](repeating: 0, count: 8)
                entry.replaceSubrange(4..<8, with: Array(originalType.utf8))
                entry.append(contentsOf: bytes[(cursor + 8)..<(cursor + 8 + entryHeader)])
                for kid in kids where kid.type != "sinf" {
                    entry.append(contentsOf: bytes[kid.offset..<(kid.offset + kid.size)])
                }
                write32(&entry, 0, UInt32(entry.count))
                entries.append(entry)
            } else {
                entries.append(Array(bytes[cursor..<(cursor + entrySize)]))
            }
            cursor += entrySize
        }
        var result = Array(bytes[stsd.offset..<(stsd.offset + 16)])
        write32(&result, 12, UInt32(entries.count))
        for entry in entries { result.append(contentsOf: entry) }
        write32(&result, 0, UInt32(result.count))
        return result
    }

    // MARK: - 盒子解析与字节工具

    private static func parseBoxes(_ bytes: [UInt8], from start: Int, to end: Int) -> [Box] {
        var boxes: [Box] = []
        var offset = start
        while offset + 8 <= end {
            var size = Int(read32(bytes, offset))
            let type = fourCC(bytes, offset + 4)
            var headerSize = 8
            if size == 1 {
                guard offset + 16 <= end else { break }
                size = Int(read64(bytes, offset + 8))
                headerSize = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= headerSize, offset + size <= end else { break }
            let children = containerTypes.contains(type)
                ? parseBoxes(bytes, from: offset + headerSize, to: offset + size)
                : nil
            boxes.append(Box(type: type, offset: offset, size: size,
                             headerSize: headerSize, children: children))
            offset += size
        }
        return boxes
    }

    private static func allBoxes(_ boxes: [Box]) -> [Box] {
        var result: [Box] = []
        for box in boxes {
            result.append(box)
            if let kids = box.children {
                result.append(contentsOf: allBoxes(kids))
            }
        }
        return result
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
    }

    private static func read64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (UInt64(read32(bytes, offset)) << 32) | UInt64(read32(bytes, offset + 4))
    }

    private static func write32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        guard offset >= 0, offset + 4 <= bytes.count else { return }
        bytes[offset] = UInt8(value >> 24)
        bytes[offset + 1] = UInt8((value >> 16) & 0xff)
        bytes[offset + 2] = UInt8((value >> 8) & 0xff)
        bytes[offset + 3] = UInt8(value & 0xff)
    }

    private static func write64(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64) {
        write32(&bytes, offset, UInt32(value >> 32))
        write32(&bytes, offset + 4, UInt32(value & 0xFFFF_FFFF))
    }

    private static func fourCC(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset >= 0, offset + 4 <= bytes.count else { return "" }
        return String(bytes: bytes[offset..<(offset + 4)], encoding: .isoLatin1) ?? ""
    }
}
