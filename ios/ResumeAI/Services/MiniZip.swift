import Foundation
import Compression

/// 极简 ZIP 读取器。
///
/// 只做一件事：给定一个 ZIP（docx / pptx / xlsx 本质都是 ZIP），
/// 把里面的条目读出来。支持 stored(0) 和 deflate(8) 两种压缩方式。
///
/// 不处理加密、不处理 zip64（这两种情况会明确报错，不会静默出错）。
enum MiniZip {

    enum ZipError: LocalizedError {
        case notZip
        case zip64
        case encrypted
        case badEntry(String)
        case inflateFailed(String)

        var errorDescription: String? {
            switch self {
            case .notZip:               return "不是有效的 ZIP"
            case .zip64:                return "用了 zip64 格式，暂不支持"
            case .encrypted:            return "文件被加密了"
            case .badEntry(let n):      return "条目损坏：\(n)"
            case .inflateFailed(let n): return "解压失败：\(n)"
            }
        }
    }

    /// 读出所有条目：路径 → 内容
    static func read(_ data: Data) throws -> [String: Data] {
        try data.withUnsafeBytes { raw -> [String: Data] in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count
            guard n > 22 else { throw ZipError.notZip }

            // ---- 1. 找 EOCD（从尾部往前找，最多找 64KB 注释）----
            let minEOCD = 22
            var eocd = -1
            var i = n - minEOCD
            let lowest = max(0, n - minEOCD - 65_535)
            while i >= lowest {
                if u32(bytes, i) == 0x0605_4b50 { eocd = i; break }
                i -= 1
            }
            guard eocd >= 0 else { throw ZipError.notZip }

            let count = Int(u16(bytes, eocd + 10))
            let cdOffset = Int(u32(bytes, eocd + 16))

            // ---- 2. 遍历中央目录 ----
            var out: [String: Data] = [:]
            var p = cdOffset
            for _ in 0..<max(count, 0) {
                guard p + 46 <= n, u32(bytes, p) == 0x0201_4b50 else {
                    throw ZipError.badEntry("中央目录在偏移 \(p) 处不合法")
                }
                let method = u16(bytes, p + 10)
                var compSize = Int(u32(bytes, p + 20))
                var uncompSize = Int(u32(bytes, p + 24))
                let nameLen = Int(u16(bytes, p + 28))
                let extraLen = Int(u16(bytes, p + 30))
                let commentLen = Int(u16(bytes, p + 32))
                let localOffset = Int(u32(bytes, p + 42))

                guard p + 46 + nameLen + extraLen + commentLen <= n else {
                    throw ZipError.badEntry("中央目录越界")
                }
                let nameData = Data(bytes[p + 46 ..< p + 46 + nameLen])
                let name = String(data: nameData, encoding: .utf8) ?? ""

                if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF {
                    throw ZipError.zip64
                }
                if method != 0 && method != 8 { throw ZipError.encrypted }

                // ---- 局部头，定位真实数据起点（局部头的 extra 长度可能和中央目录不同）----
                guard localOffset + 30 <= n, u32(bytes, localOffset) == 0x0403_4b50 else {
                    throw ZipError.badEntry("局部头不合法：\(name)")
                }
                let lNameLen = Int(u16(bytes, localOffset + 26))
                let lExtraLen = Int(u16(bytes, localOffset + 28))
                let dataStart = localOffset + 30 + lNameLen + lExtraLen
                guard dataStart + compSize <= n else { throw ZipError.badEntry("数据越界：\(name)") }

                let comp = Data(bytes[dataStart ..< dataStart + compSize])
                if !name.isEmpty {
                    if method == 0 {
                        out[name] = comp
                    } else {
                        out[name] = try inflate(comp, expected: uncompSize, name: name)
                    }
                }
                p += 46 + nameLen + extraLen + commentLen
            }
            return out
        }
    }

    // MARK: - 解压（raw DEFLATE）

    private static func inflate(_ src: Data, expected: Int, name: String) throws -> Data {
        guard !src.isEmpty else { return Data() }
        // 有些写入器不填 uncompressedSize，这里逐步放大试
        var capacity = expected > 0 ? expected : max(src.count * 4, 4096)
        for _ in 0..<6 {
            var dst = Data(count: capacity)
            let written: Int = dst.withUnsafeMutableBytes { dbuf in
                src.withUnsafeBytes { sbuf in
                    guard let d = dbuf.bindMemory(to: UInt8.self).baseAddress,
                          let s = sbuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, capacity, s, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written > 0 && (expected <= 0 || written == expected) {
                return dst.prefix(written)
            }
            if written == 0 && expected > 0 { break }   // 数据有问题
            capacity *= 4
        }
        // 再试一次：要多少给多少
        var dst = Data(count: capacity)
        let written: Int = dst.withUnsafeMutableBytes { dbuf in
            src.withUnsafeBytes { sbuf in
                guard let d = dbuf.bindMemory(to: UInt8.self).baseAddress,
                      let s = sbuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, capacity, s, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw ZipError.inflateFailed(name) }
        return dst.prefix(written)
    }

    // MARK: - 小端读取

    private static func u16(_ b: UnsafeBufferPointer<UInt8>, _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private static func u32(_ b: UnsafeBufferPointer<UInt8>, _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
}
