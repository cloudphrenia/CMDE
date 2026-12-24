import Foundation

/// Complete, dependency-free Mac OS Roman <-> Unicode converter and classic Mac filename sanitizer.
public enum MacRoman {
    /// Exact Unicode scalar mapping for MacRoman bytes 0x80...0xFF (RFC / Apple Unicode mapping table).
    private static let highTable: [UInt32] = [
        // 0x80 - 0x8F
        0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1,
        0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
        // 0x90 - 0x9F
        0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3,
        0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
        // 0xA0 - 0xAF
        0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF,
        0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
        // 0xB0 - 0xBF
        0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211,
        0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
        // 0xC0 - 0xCF
        0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB,
        0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
        // 0xD0 - 0xDF
        0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA,
        0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
        // 0xE0 - 0xEF
        0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1,
        0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
        // 0xF0 - 0xFF
        0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC,
        0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7
    ]

    /// Classic Mac HFS case-folding table (used for catalog B-tree key comparisons).
    /// Maps ASCII lowercase a-z to A-Z and MacRoman accented lowercase to uppercase equivalents.
    public static func hfsUppercase(_ byte: UInt8) -> UInt8 {
        if byte >= 0x61 && byte <= 0x7A {
            return byte - 0x20
        }
        switch byte {
        case 0x8A: return 0x80 // ä -> Ä
        case 0x8C: return 0x81 // å -> Å
        case 0x8D: return 0x82 // ç -> Ç
        case 0x8E: return 0x83 // é -> É
        case 0x96: return 0x84 // ñ -> Ñ
        case 0x9A: return 0x85 // ö -> Ö
        case 0x9F: return 0x86 // ü -> Ü
        case 0xBE: return 0xAE // æ -> Æ
        case 0xBF: return 0xAF // ø -> Ø
        case 0xCF: return 0xCE // œ -> Œ
        case 0x88: return 0xCB // à -> À
        case 0x8B: return 0xCC // ã -> Ã
        case 0x9B: return 0xCD // õ -> Õ
        case 0xD8: return 0xD9 // ÿ -> Ÿ
        case 0x89: return 0xE5 // â -> Â
        case 0x90: return 0xE6 // ê -> Ê
        case 0x87: return 0xE7 // á -> Á
        case 0x91: return 0xE8 // ë -> Ë
        case 0x8F: return 0xE9 // è -> È
        case 0x92: return 0xEA // í -> Í
        case 0x94: return 0xEB // î -> Î
        case 0x95: return 0xEC // ï -> Ï
        case 0x93: return 0xED // ì -> Ì
        case 0x97: return 0xEE // ó -> Ó
        case 0x99: return 0xEF // ô -> Ô
        case 0x98: return 0xF1 // ò -> Ò
        case 0x9C: return 0xF2 // ú -> Ú
        case 0x9E: return 0xF3 // û -> Û
        case 0x9D: return 0xF4 // ù -> Ù
        default: return byte
        }
    }

    public static func decode(_ data: Data) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(data.count)
        for byte in data {
            if byte < 0x80 {
                scalars.append(UnicodeScalar(byte))
            } else {
                let codePoint = highTable[Int(byte - 0x80)]
                if let scalar = UnicodeScalar(codePoint) {
                    scalars.append(scalar)
                }
            }
        }
        return String(scalars)
    }

    /// Encodes a String to MacRoman bytes (best-effort, falling back to '?' for unmapped scalars).
    public static func encode(_ string: String) -> Data {
        var result = Data()
        result.reserveCapacity(string.count)
        for scalar in string.unicodeScalars {
            if scalar.value < 0x80 {
                result.append(UInt8(scalar.value))
            } else if let idx = highTable.firstIndex(of: scalar.value) {
                result.append(UInt8(0x80 + idx))
            } else {
                result.append(0x3F) // '?'
            }
        }
        return result
    }

    /// Sanitizes an HFS filename for safe extraction to a macOS POSIX/APFS filesystem.
    /// - Classic HFS uses `:` as path separator and allows `/` inside filenames.
    /// - macOS POSIX uses `/` as path separator, and Finder displays POSIX `:` as `/`.
    /// - Null bytes and `.`/`..` are neutralized to prevent path traversal.
    public static func sanitizeFilenameForPOSIX(_ hfsName: String, preserveFinderSlashAsColon: Bool = true) -> String {
        var cleaned = ""
        cleaned.reserveCapacity(hfsName.count)
        for scalar in hfsName.unicodeScalars {
            if scalar.value == 0 {
                continue
            } else if scalar == "/" {
                // On macOS, a literal ':' in a POSIX filename is displayed by Finder as '/'
                cleaned.append(preserveFinderSlashAsColon ? ":" : "-")
            } else if scalar == ":" {
                cleaned.append("-")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "_\(cleaned.isEmpty ? "unnamed" : cleaned)"
        }
        return cleaned
    }
}
