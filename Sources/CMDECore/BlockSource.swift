import Foundation
import Darwin

/// Errors that can occur when reading from a disc image or block device.
public enum CMDEError: LocalizedError, Equatable {
    case fileOpenFailed(path: String, errno: Int32)
    case permissionDenied(path: String)
    case deviceBusy(path: String)
    case readFailed(offset: UInt64, length: Int, errno: Int32)
    case unexpectedEOF(offset: UInt64, expected: Int, actual: Int)
    case invalidHFSHeader(String)
    case invalidBTree(String)
    case noHFSVolumeFound
    case unsupportedVolumeFormat(String)
    case extractionFailed(String)
    case unmountFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .fileOpenFailed(let path, let err):
            return "Could not open '\(path)': \(String(cString: strerror(err))) (errno \(err))"
        case .permissionDenied(let path):
            return "Permission denied opening '\(path)'. Unmount the disc or authorize disc imaging to read raw optical media."
        case .deviceBusy(let path):
            return "Device '\(path)' is currently busy. Unmount any mounted ISO 9660 volume on this disc first."
        case .readFailed(let offset, let length, let err):
            return "Read failed at offset \(offset) (\(length) bytes): \(String(cString: strerror(err)))"
        case .unexpectedEOF(let offset, let expected, let actual):
            return "Unexpected end of data at offset \(offset) (requested \(expected) bytes, read \(actual))."
        case .invalidHFSHeader(let reason):
            return "Invalid HFS volume header: \(reason)"
        case .invalidBTree(let reason):
            return "Invalid HFS B-tree structure: \(reason)"
        case .noHFSVolumeFound:
            return "No Classic Mac HFS volume was found on this disc or image."
        case .unsupportedVolumeFormat(let detail):
            return "Unsupported volume format: \(detail)"
        case .extractionFailed(let reason):
            return "Extraction failed: \(reason)"
        case .unmountFailed(let reason):
            return "Could not unmount volume: \(reason)"
        case .cancelled:
            return "Operation was cancelled."
        }
    }
}

/// Thread-safe random-access source of bytes (file, raw block device, sliced partition, or raw CD sectors).
public protocol BlockSource: AnyObject, Sendable {
    var totalSize: UInt64 { get }
    var displayName: String { get }
    func read(offset: UInt64, count: Int) throws -> Data
}

/// Raw POSIX `pread`-backed block source with automatic sector-aligned buffering for macOS `/dev/rdiskN` devices.
public final class FileBlockSource: BlockSource, @unchecked Sendable {
    private let fd: Int32
    public let path: String
    public let totalSize: UInt64
    public let displayName: String
    public let sectorAlignment: UInt64
    public let isRawDevice: Bool

    public init(path: String, knownSize: UInt64? = nil, sectorAlignment: UInt64? = nil) throws {
        self.path = path
        self.displayName = URL(fileURLWithPath: path).lastPathComponent

        let openedFD = open(path, O_RDONLY)
        if openedFD < 0 {
            let err = errno
            if err == EACCES || err == EPERM {
                throw CMDEError.permissionDenied(path: path)
            } else if err == EBUSY {
                throw CMDEError.deviceBusy(path: path)
            }
            throw CMDEError.fileOpenFailed(path: path, errno: err)
        }
        self.fd = openedFD

        var st = stat()
        if fstat(openedFD, &st) != 0 {
            let err = errno
            close(openedFD)
            throw CMDEError.fileOpenFailed(path: path, errno: err)
        }

        let mode = st.st_mode & S_IFMT
        let rawDev = (mode == S_IFCHR || mode == S_IFBLK)
        self.isRawDevice = rawDev

        if rawDev {
            // Query macOS disk ioctls for block size and block count (DKIOCGETBLOCKSIZE / DKIOCGETBLOCKCOUNT)
            // DKIOCGETBLOCKSIZE = _IOR('d', 24, uint32_t) = 0x40046418
            // DKIOCGETBLOCKCOUNT = _IOR('d', 25, uint64_t) = 0x40086419
            var blockSize: UInt32 = 2048
            var blockCount: UInt64 = 0
            let DKIOCGETBLOCKSIZE: UInt = 0x40046418
            let DKIOCGETBLOCKCOUNT: UInt = 0x40086419

            _ = ioctl(openedFD, DKIOCGETBLOCKSIZE, &blockSize)
            _ = ioctl(openedFD, DKIOCGETBLOCKCOUNT, &blockCount)

            let resolvedAlign = sectorAlignment ?? UInt64(max(blockSize, 512))
            self.sectorAlignment = resolvedAlign

            if let known = knownSize, known > 0 {
                self.totalSize = known
            } else if blockCount > 0 {
                self.totalSize = blockCount * UInt64(blockSize)
            } else {
                // Fallback via lseek
                let endPos = lseek(openedFD, 0, SEEK_END)
                self.totalSize = endPos > 0 ? UInt64(endPos) : 0
            }
        } else {
            self.sectorAlignment = sectorAlignment ?? 1
            self.totalSize = knownSize ?? UInt64(max(0, st.st_size))
        }
    }

    deinit {
        close(fd)
    }

    public func read(offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard count > 0 else {
            throw CMDEError.readFailed(offset: offset, length: count, errno: EINVAL)
        }

        if isRawDevice || sectorAlignment > 1 {
            return try readAligned(offset: offset, count: count)
        }
        return try preadExact(offset: offset, count: count)
    }

    private func readAligned(offset: UInt64, count: Int) throws -> Data {
        let align = max(sectorAlignment, 512)
        let alignedStart = (offset / align) * align
        let endOffset = offset + UInt64(count)
        let alignedEnd = ((endOffset + align - 1) / align) * align
        let alignedLength = Int(alignedEnd - alignedStart)

        let rawData = try preadExact(offset: alignedStart, count: alignedLength)
        let sliceStart = Int(offset - alignedStart)
        let sliceEnd = sliceStart + count
        guard sliceEnd <= rawData.count else {
            throw CMDEError.unexpectedEOF(offset: offset, expected: count, actual: max(0, rawData.count - sliceStart))
        }
        return Data(rawData[sliceStart ..< sliceEnd])
    }

    private func preadExact(offset: UInt64, count: Int) throws -> Data {
        var buffer = Data(count: count)
        var totalRead = 0
        try buffer.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress else { return }
            while totalRead < count {
                let n = Darwin.pread(
                    fd,
                    basePtr.advanced(by: totalRead),
                    count - totalRead,
                    off_t(offset + UInt64(totalRead))
                )
                if n < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    throw CMDEError.readFailed(offset: offset + UInt64(totalRead), length: count - totalRead, errno: err)
                }
                if n == 0 {
                    break
                }
                totalRead += n
            }
        }
        if totalRead < count {
            throw CMDEError.unexpectedEOF(offset: offset, expected: count, actual: totalRead)
        }
        return buffer
    }
}

/// A view onto a subrange of another `BlockSource` (for partitions inside APM or wrappers).
public final class SlicedBlockSource: BlockSource, @unchecked Sendable {
    public let base: BlockSource
    public let baseOffset: UInt64
    public let totalSize: UInt64
    public let displayName: String

    public init(base: BlockSource, offset: UInt64, length: UInt64, displayName: String? = nil) {
        self.base = base
        self.baseOffset = offset
        let available = base.totalSize > offset ? base.totalSize - offset : 0
        self.totalSize = min(length, available)
        self.displayName = displayName ?? base.displayName
    }

    public func read(offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard offset + UInt64(count) <= totalSize else {
            let actual = offset < totalSize ? Int(totalSize - offset) : 0
            throw CMDEError.unexpectedEOF(offset: offset, expected: count, actual: actual)
        }
        return try base.read(offset: baseOffset + offset, count: count)
    }
}

/// Translates 2352-byte raw CD-ROM sector images (`.bin` / `.img` with CD sync headers)
/// into standard 2048-byte logical data sectors (supports Mode 1 and Mode 2 Form 1).
public final class RawCDSectorBlockSource: BlockSource, @unchecked Sendable {
    public static let rawSectorSize: UInt64 = 2352
    public static let logicalSectorSize: UInt64 = 2048
    public static let syncPattern: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    public let base: BlockSource
    public let userDataOffset: Int
    public let totalSize: UInt64
    public let displayName: String
    public let modeDescription: String

    /// Returns a `RawCDSectorBlockSource` if `base` begins with a valid 2352-byte CD-ROM sync pattern, else nil.
    public static func detect(wrapping base: BlockSource) -> RawCDSectorBlockSource? {
        guard base.totalSize >= rawSectorSize * 2 else { return nil }
        guard let sector0 = try? base.read(offset: 0, count: 24),
              let sector1 = try? base.read(offset: rawSectorSize, count: 16) else {
            return nil
        }
        let s0 = Array(sector0.prefix(12))
        let s1 = Array(sector1.prefix(12))
        guard s0 == syncPattern, s1 == syncPattern else {
            return nil
        }

        let modeByte = sector0[15]
        let dataOffset: Int
        let desc: String
        if modeByte == 1 {
            dataOffset = 16
            desc = "Mode 1 (2352-byte raw CD sectors)"
        } else if modeByte == 2 {
            // Mode 2 Form 1 has 8-byte subheader after the 16-byte header
            dataOffset = 24
            desc = "Mode 2 Form 1 (2352-byte raw CD sectors)"
        } else {
            return nil
        }
        return RawCDSectorBlockSource(base: base, userDataOffset: dataOffset, modeDescription: desc)
    }

    private init(base: BlockSource, userDataOffset: Int, modeDescription: String) {
        self.base = base
        self.userDataOffset = userDataOffset
        self.modeDescription = modeDescription
        let sectorCount = base.totalSize / Self.rawSectorSize
        self.totalSize = sectorCount * Self.logicalSectorSize
        self.displayName = base.displayName
    }

    public func read(offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard offset + UInt64(count) <= totalSize else {
            let actual = offset < totalSize ? Int(totalSize - offset) : 0
            throw CMDEError.unexpectedEOF(offset: offset, expected: count, actual: actual)
        }

        var output = Data(capacity: count)
        var remaining = count
        var currentOffset = offset

        while remaining > 0 {
            let sectorIndex = currentOffset / Self.logicalSectorSize
            let offsetInSector = Int(currentOffset % Self.logicalSectorSize)
            let chunkSize = min(remaining, Int(Self.logicalSectorSize) - offsetInSector)
            let rawOffset = sectorIndex * Self.rawSectorSize + UInt64(userDataOffset + offsetInSector)
            let chunk = try base.read(offset: rawOffset, count: chunkSize)
            output.append(chunk)
            remaining -= chunkSize
            currentOffset += UInt64(chunkSize)
        }
        return output
    }
}

/// In-memory `BlockSource` for unit testing and synthetic volumes.
public final class DataBlockSource: BlockSource, @unchecked Sendable {
    private let data: Data
    public let totalSize: UInt64
    public let displayName: String

    public init(data: Data, displayName: String = "MemoryImage") {
        self.data = data
        self.totalSize = UInt64(data.count)
        self.displayName = displayName
    }

    public func read(offset: UInt64, count: Int) throws -> Data {
        if count == 0 { return Data() }
        guard offset <= UInt64(Int.max),
              let start = Int(exactly: offset),
              start + count <= data.count else {
            let actual = offset < totalSize ? Int(totalSize - offset) : 0
            throw CMDEError.unexpectedEOF(offset: offset, expected: count, actual: actual)
        }
        return Data(data[data.startIndex + start ..< data.startIndex + start + count])
    }
}
