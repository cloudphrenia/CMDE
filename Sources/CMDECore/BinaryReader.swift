import Foundation

/// Safe, bounds-checked big-endian binary parsing helpers for Classic Mac structures.
public enum BinaryReader {
    public static func readUInt8(_ data: Data, at offset: Int) -> UInt8? {
        guard offset >= 0, offset + 1 <= data.count else { return nil }
        return data[data.startIndex + offset]
    }

    public static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let idx = data.startIndex + offset
        return (UInt16(data[idx]) << 8) | UInt16(data[idx + 1])
    }

    public static func readInt16BE(_ data: Data, at offset: Int) -> Int16? {
        guard let v = readUInt16BE(data, at: offset) else { return nil }
        return Int16(bitPattern: v)
    }

    public static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let idx = data.startIndex + offset
        return (UInt32(data[idx]) << 24)
            | (UInt32(data[idx + 1]) << 16)
            | (UInt32(data[idx + 2]) << 8)
            | UInt32(data[idx + 3])
    }

    public static func readInt32BE(_ data: Data, at offset: Int) -> Int32? {
        guard let v = readUInt32BE(data, at: offset) else { return nil }
        return Int32(bitPattern: v)
    }

    public static func readSlice(_ data: Data, at offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return nil }
        let start = data.startIndex + offset
        return Data(data[start ..< (start + count)])
    }

    /// Reads a classic Mac Pascal string (1-byte length prefix followed by MacRoman bytes).
    public static func readPascalString(_ data: Data, at offset: Int, maxFieldLength: Int? = nil) -> (text: String, raw: Data)? {
        guard let length = readUInt8(data, at: offset) else { return nil }
        let len = Int(length)
        if let maxLen = maxFieldLength, len > maxLen {
            return nil
        }
        guard let raw = readSlice(data, at: offset + 1, count: len) else { return nil }
        return (MacRoman.decode(raw), raw)
    }

    /// Reads a null-terminated ASCII string from a fixed-size field (used in Apple Partition Map).
    public static func readCString(_ data: Data, at offset: Int, maxLength: Int) -> String? {
        guard let slice = readSlice(data, at: offset, count: maxLength) else { return nil }
        let trimmed: Data
        if let nullIdx = slice.firstIndex(of: 0) {
            trimmed = slice[slice.startIndex ..< nullIdx]
        } else {
            trimmed = slice
        }
        return String(data: trimmed, encoding: .ascii) ?? MacRoman.decode(trimmed)
    }

    /// Decodes a 4-byte OSType (Type / Creator code) as printable MacRoman or hex fallback.
    public static func formatOSType(_ raw: Data) -> String {
        guard raw.count == 4 else { return "" }
        if raw.allSatisfy({ $0 == 0 }) {
            return ""
        }
        let printable = raw.allSatisfy { $0 >= 0x20 && $0 != 0x7F }
        if printable {
            return MacRoman.decode(raw)
        }
        return raw.map { String(format: "%02X", $0) }.joined()
    }
}

/// Big-endian writing helpers for AppleDouble, MacBinary, and tests.
public enum BinaryWriter {
    public static func appendUInt16BE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    public static func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    public static func appendInt32BE(_ value: Int32, to data: inout Data) {
        appendUInt32BE(UInt32(bitPattern: value), to: &data)
    }
}
