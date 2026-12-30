import Foundation

public enum TraceError: Error, Equatable, Sendable { case badHeader, unsupportedVersion, truncated, checksumMismatch, mixedTimescale, notIncreasing }

/// 轨迹分块的二进制编码。时间为整数增量，空间量为 Float32，末尾带 CRC32。压缩由应用层处理。
public enum TracePacking {
    static let magic: [UInt8] = Array("SPT1".utf8)

    public static func encode(_ samples: [TrackSample]) throws -> Data {
        var d = Data(magic)
        guard let first = samples.first else {
            put(UInt32(0), &d); put(Int32(1), &d); put(Int64(0), &d)
            put(crc32(d), &d)
            return d
        }
        let scale = first.time.timescale
        guard samples.allSatisfy({ $0.time.timescale == scale }) else { throw TraceError.mixedTimescale }
        put(UInt32(samples.count), &d)
        put(scale, &d)
        put(first.time.tick, &d)
        var last = first.time.tick
        for (i, s) in samples.enumerated() {
            let delta = s.time.tick - last
            guard delta >= 0, i == 0 || delta > 0, delta <= Int64(UInt32.max) else { throw TraceError.notIncreasing }
            put(UInt32(delta), &d)
            last = s.time.tick
            d.append(s.state.rawValue)
            put(UInt16(truncatingIfNeeded: s.calibration), &d)
            put(s.flags.rawValue, &d)
            for v in [s.pixelX, s.pixelY, s.x, s.y, s.confidence] { put((v.map { Float($0) } ?? .nan).bitPattern, &d) }
        }
        put(crc32(d), &d)
        return d
    }

    public static func decode(_ data: Data) throws -> [TrackSample] {
        let b = [UInt8](data)
        guard b.count >= 24 else { throw TraceError.truncated }
        guard Array(b[0..<3]) == Array(magic[0..<3]) else { throw TraceError.badHeader }
        guard b[3] == magic[3] else { throw TraceError.unsupportedVersion }
        var p = b.count - 4
        let stored: UInt32 = get(b, &p)
        guard crc32(Data(b[0..<(b.count - 4)])) == stored else { throw TraceError.checksumMismatch }
        p = 4
        let count: UInt32 = get(b, &p), scale: Int32 = get(b, &p)
        var tick: Int64 = get(b, &p)
        guard scale > 0, b.count == 24 + Int(count) * 31 else { throw TraceError.truncated }
        return try (0..<count).map { _ in
            let delta: UInt32 = get(b, &p)
            tick += Int64(delta)
            guard let state = TrackingState(rawValue: b[p]) else { throw TraceError.badHeader }
            p += 1
            let calibration: UInt16 = get(b, &p), flags: UInt32 = get(b, &p)
            var v: [Double?] = []
            for _ in 0..<5 {
                let bits: UInt32 = get(b, &p), f = Float(bitPattern: bits)
                v.append(f.isNaN ? nil : Double(f))
            }
            return TrackSample(time: SampleTime(tick: tick, timescale: scale), state: state, pixelX: v[0], pixelY: v[1], x: v[2], y: v[3],
                               confidence: v[4], calibration: Int(calibration), flags: QualityFlags(rawValue: flags))
        }
    }

    private static func put<T: FixedWidthInteger>(_ v: T, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    private static func get<T: FixedWidthInteger>(_ b: [UInt8], _ p: inout Int) -> T {
        var v = T.zero
        for i in 0..<MemoryLayout<T>.size { v |= T(truncatingIfNeeded: b[p + i]) << T(8 * i) }
        p += MemoryLayout<T>.size
        return v
    }

    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }
    public static func crc32(_ d: Data) -> UInt32 {
        ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }
}
