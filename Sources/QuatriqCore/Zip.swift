// SPDX-License-Identifier: AGPL-3.0-only
import Compression
import Foundation

/// Reads files out of a zip (a 3MF is one). Sizes are checked before memory is set aside, so a hostile file can't
/// ask for more than `limit`.
struct Zip {
    private struct Entry { var method: Int, packed: Int, size: Int, offset: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]
    private static let limit = 768 << 20

    init(_ data: Data) throws {
        self.data = Data(data)
        let d = self.data, n = d.count
        guard n > 22 else { throw ModelFileError.damaged("it's too short") }
        var e = n - 22
        let floor = max(0, n - 22 - 65535)
        while e >= floor, d.u32(e) != 0x06054b50 { e -= 1 }
        guard e >= floor else { throw ModelFileError.damaged("its index is missing") }
        let count = d.u16(e + 10)
        var p = d.u32(e + 16)
        for _ in 0..<count {
            guard p + 46 <= n, d.u32(p) == 0x02014b50 else { throw ModelFileError.damaged("its index is cut off") }
            let nameLen = d.u16(p + 28), extra = d.u16(p + 30), comment = d.u16(p + 32)
            guard p + 46 + nameLen <= n else { throw ModelFileError.damaged("its index is cut off") }
            let name = String(decoding: d[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            entries[Self.key(name)] = Entry(method: d.u16(p + 10), packed: d.u32(p + 20), size: d.u32(p + 24), offset: d.u32(p + 42))
            p += 46 + nameLen + extra + comment
        }
    }

    private static func key(_ s: String) -> String { (s.hasPrefix("/") ? String(s.dropFirst()) : s).lowercased() }
    var names: [String] { Array(entries.keys) }

    func file(_ name: String) throws -> Data? {
        guard let e = entries[Self.key(name)] else { return nil }
        guard e.size <= Self.limit else { throw ModelFileError.damaged("a part of it is too big to open on a phone") }
        guard e.offset + 30 <= data.count, data.u32(e.offset) == 0x04034b50 else { throw ModelFileError.damaged("\(name) is missing") }
        let start = e.offset + 30 + data.u16(e.offset + 26) + data.u16(e.offset + 28)
        guard start + e.packed <= data.count else { throw ModelFileError.damaged("\(name) is cut off") }
        let packed = data.subdata(in: start..<(start + e.packed))
        if e.method == 0 { return packed }
        guard e.method == 8 else { throw ModelFileError.damaged("\(name) is packed in a way this app can't read") }
        guard e.size > 0 else { return Data() }
        var out = Data(count: e.size)
        let got = out.withUnsafeMutableBytes { o in
            packed.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, e.size,
                                          i.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard got == e.size else { throw ModelFileError.damaged("\(name) didn't unpack") }
        return out
    }
}

extension Data {
    func u16(_ i: Int) -> Int { i >= 0 && i + 2 <= count ? Int(self[i]) | Int(self[i + 1]) << 8 : 0 }
    func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
}
