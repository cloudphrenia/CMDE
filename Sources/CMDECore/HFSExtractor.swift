import Foundation
import Darwin

/// Fork and metadata preservation mode for extracting Classic Mac files.
public enum ExtractionFormat: String, CaseIterable, Identifiable, Sendable {
    case nativeMacOS = "native"
    case macBinaryIII = "macbinary"
    case appleDouble = "appledouble"
    case dataForkOnly = "data"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nativeMacOS: return "Native macOS (Extended Attributes)"
        case .macBinaryIII: return "MacBinary III (.bin)"
        case .appleDouble: return "AppleDouble (._ Sidecar Files)"
        case .dataForkOnly: return "Data Fork Only"
        }
    }

    public var subtitle: String {
        switch self {
        case .nativeMacOS:
            return "Recommended on APFS/HFS+. Preserves Resource Forks and Finder Type/Creator codes natively."
        case .macBinaryIII:
            return "Single-file archive format ideal for SheepShaver, Basilisk II, Mini vMac, and long-term preservation."
        case .appleDouble:
            return "Writes data fork normally with a ._ sidecar for Resource Fork & metadata. Safe for NAS/FAT/exFAT."
        case .dataForkOnly:
            return "Extracts only file data forks without resource forks or Finder metadata."
        }
    }
}

/// Configuration options for an extraction run.
public struct ExtractionOptions: Sendable {
    public var format: ExtractionFormat
    public var includeInvisibleFiles: Bool
    public var includeClassicSystemFiles: Bool
    public var preserveTimestamps: Bool
    public var createRootVolumeFolder: Bool
    public var overwriteExisting: Bool

    public init(
        format: ExtractionFormat = .nativeMacOS,
        includeInvisibleFiles: Bool = false,
        includeClassicSystemFiles: Bool = false,
        preserveTimestamps: Bool = true,
        createRootVolumeFolder: Bool = true,
        overwriteExisting: Bool = true
    ) {
        self.format = format
        self.includeInvisibleFiles = includeInvisibleFiles
        self.includeClassicSystemFiles = includeClassicSystemFiles
        self.preserveTimestamps = preserveTimestamps
        self.createRootVolumeFolder = createRootVolumeFolder
        self.overwriteExisting = overwriteExisting
    }
}

/// Real-time extraction progress snapshot.
public struct ExtractionProgress: Sendable {
    public let filesCompleted: Int
    public let totalFiles: Int
    public let bytesWritten: UInt64
    public let totalBytes: UInt64
    public let currentItem: String

    public init(filesCompleted: Int, totalFiles: Int, bytesWritten: UInt64, totalBytes: UInt64, currentItem: String) {
        self.filesCompleted = filesCompleted
        self.totalFiles = totalFiles
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.currentItem = currentItem
    }

    public var fractionCompleted: Double {
        if totalBytes > 0 {
            return min(1.0, Double(bytesWritten) / Double(totalBytes))
        }
        if totalFiles > 0 {
            return min(1.0, Double(filesCompleted) / Double(totalFiles))
        }
        return 0
    }
}

/// Result summary returned after an extraction completes.
public struct ExtractionSummary: Sendable {
    public let destinationURL: URL
    public let filesExtracted: Int
    public let foldersCreated: Int
    public let dataBytesExtracted: UInt64
    public let resourceBytesExtracted: UInt64
    public let warnings: [String]
}

/// Extracts files and folder hierarchies from an `HFSVolume` to a local destination directory.
public final class HFSExtractor: @unchecked Sendable {
    public let volume: HFSVolume

    public init(volume: HFSVolume) {
        self.volume = volume
    }

    /// Extracts the selected nodes (or the whole volume if `nodes` is empty or contains `rootNode`) into `destinationDirectory`.
    public func extract(
        nodes: [HFSNode],
        to destinationDirectory: URL,
        options: ExtractionOptions = ExtractionOptions(),
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (ExtractionProgress) -> Void = { _ in }
    ) throws -> ExtractionSummary {
        let targets = nodes.isEmpty ? [volume.rootNode] : nodes

        // Pre-calculate total files and bytes for smooth progress reporting
        var totalFiles = 0
        var totalBytes: UInt64 = 0
        for node in targets {
            let counts = countWork(node: node, options: options, isRoot: node.cnid == HFSVolume.rootFolderCNID)
            totalFiles += counts.files
            totalBytes += counts.bytes
        }

        let fm = FileManager.default
        let baseOutputURL: URL
        if targets.count == 1 && targets[0].cnid == HFSVolume.rootFolderCNID {
            if options.createRootVolumeFolder {
                let safeVolName = MacRoman.sanitizeFilenameForPOSIX(volume.mdb.volumeName)
                baseOutputURL = destinationDirectory.appendingPathComponent(safeVolName, isDirectory: true)
            } else {
                baseOutputURL = destinationDirectory
            }
        } else {
            baseOutputURL = destinationDirectory
        }

        try fm.createDirectory(at: baseOutputURL, withIntermediateDirectories: true)

        var filesExtracted = 0
        var foldersCreated = 0
        var dataBytesExtracted: UInt64 = 0
        var resourceBytesExtracted: UInt64 = 0
        var bytesWritten: UInt64 = 0
        var warnings: [String] = []

        func report(_ name: String) {
            onProgress(ExtractionProgress(
                filesCompleted: filesExtracted,
                totalFiles: totalFiles,
                bytesWritten: bytesWritten,
                totalBytes: totalBytes,
                currentItem: name
            ))
        }

        func shouldSkip(_ node: HFSNode) -> Bool {
            if node.cnid == HFSVolume.rootFolderCNID { return false }
            if !options.includeClassicSystemFiles && node.isClassicSystemMetadata {
                return true
            }
            if !options.includeInvisibleFiles && node.isInvisible {
                return true
            }
            return false
        }

        func extractRecursive(_ node: HFSNode, into parentDir: URL, isVolumeRoot: Bool) throws {
            if isCancelled() { throw CMDEError.cancelled }
            if !isVolumeRoot && shouldSkip(node) { return }

            if node.isFolder {
                let targetDir: URL
                if isVolumeRoot {
                    targetDir = parentDir
                } else {
                    let safeName = MacRoman.sanitizeFilenameForPOSIX(node.name)
                    targetDir = uniqueURL(base: parentDir.appendingPathComponent(safeName, isDirectory: true), overwrite: options.overwriteExisting, isDirectory: true)
                    try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    foldersCreated += 1
                }

                for child in node.children {
                    try extractRecursive(child, into: targetDir, isVolumeRoot: false)
                }

                // Apply folder FinderInfo and timestamps AFTER extracting children so mtime stays accurate
                if options.format == .nativeMacOS && !node.finderInfo.allSatisfy({ $0 == 0 }) {
                    _ = setXattr(path: targetDir.path, name: "com.apple.FinderInfo", data: node.finderInfo)
                }
                if options.preserveTimestamps {
                    applyTimestamps(node: node, to: targetDir.path)
                }
            } else {
                report(node.name)
                do {
                    let written = try extractSingleFile(node, into: parentDir, options: options, isCancelled: isCancelled) { delta in
                        bytesWritten += delta
                        report(node.name)
                    }
                    filesExtracted += 1
                    dataBytesExtracted += written.dataBytes
                    resourceBytesExtracted += written.resourceBytes
                } catch CMDEError.cancelled {
                    throw CMDEError.cancelled
                } catch {
                    warnings.append("\(node.name): \(error.localizedDescription)")
                }
            }
        }

        for node in targets {
            let isRoot = (node.cnid == HFSVolume.rootFolderCNID)
            try extractRecursive(node, into: baseOutputURL, isVolumeRoot: isRoot)
        }

        report("Complete")
        return ExtractionSummary(
            destinationURL: baseOutputURL,
            filesExtracted: filesExtracted,
            foldersCreated: foldersCreated,
            dataBytesExtracted: dataBytesExtracted,
            resourceBytesExtracted: resourceBytesExtracted,
            warnings: warnings
        )
    }

    // MARK: - Single File Extraction

    private func extractSingleFile(
        _ node: HFSNode,
        into directory: URL,
        options: ExtractionOptions,
        isCancelled: () -> Bool,
        onBytes: (UInt64) -> Void
    ) throws -> (dataBytes: UInt64, resourceBytes: UInt64) {
        let baseName = MacRoman.sanitizeFilenameForPOSIX(node.name)

        switch options.format {
        case .nativeMacOS:
            let destURL = uniqueURL(base: directory.appendingPathComponent(baseName, isDirectory: false), overwrite: options.overwriteExisting, isDirectory: false)
            let dataWritten = try writeForkToFile(node: node, fork: .data, destURL: destURL, isCancelled: isCancelled, onBytes: onBytes)

            var rsrcWritten: UInt64 = 0
            if node.resourceForkSize > 0 {
                let rsrcData = try volume.readForkData(node: node, fork: .resource)
                if isCancelled() { throw CMDEError.cancelled }
                try writeNativeResourceFork(rsrcData, to: destURL)
                rsrcWritten = UInt64(rsrcData.count)
                onBytes(rsrcWritten)
            }

            if !node.finderInfo.allSatisfy({ $0 == 0 }) {
                // Clear kIsOnDesk (0x0001) while keeping Type/Creator/Bundle/CustomIcon/Invisible
                var fi = node.finderInfo
                if fi.count == 32 {
                    fi[9] &= ~0x01
                }
                _ = setXattr(path: destURL.path, name: "com.apple.FinderInfo", data: fi)
            }

            if options.preserveTimestamps {
                applyTimestamps(node: node, to: destURL.path)
            }
            return (dataWritten, rsrcWritten)

        case .dataForkOnly:
            let destURL = uniqueURL(base: directory.appendingPathComponent(baseName, isDirectory: false), overwrite: options.overwriteExisting, isDirectory: false)
            let dataWritten = try writeForkToFile(node: node, fork: .data, destURL: destURL, isCancelled: isCancelled, onBytes: onBytes)
            if options.preserveTimestamps {
                applyTimestamps(node: node, to: destURL.path)
            }
            return (dataWritten, 0)

        case .appleDouble:
            let destURL = uniqueURL(base: directory.appendingPathComponent(baseName, isDirectory: false), overwrite: options.overwriteExisting, isDirectory: false)
            let dataWritten = try writeForkToFile(node: node, fork: .data, destURL: destURL, isCancelled: isCancelled, onBytes: onBytes)

            var rsrcWritten: UInt64 = 0
            let hasFinderInfo = !node.finderInfo.allSatisfy({ $0 == 0 })
            if node.resourceForkSize > 0 || hasFinderInfo {
                let rsrcData = node.resourceForkSize > 0 ? try volume.readForkData(node: node, fork: .resource) : Data()
                if isCancelled() { throw CMDEError.cancelled }
                let adData = Self.encodeAppleDouble(node: node, resourceFork: rsrcData)
                let sidecarName = "._" + destURL.lastPathComponent
                let sidecarURL = destURL.deletingLastPathComponent().appendingPathComponent(sidecarName)
                try adData.write(to: sidecarURL, options: .atomic)
                rsrcWritten = UInt64(rsrcData.count)
                if rsrcWritten > 0 { onBytes(rsrcWritten) }
                if options.preserveTimestamps {
                    applyTimestamps(node: node, to: sidecarURL.path)
                }
            }

            if options.preserveTimestamps {
                applyTimestamps(node: node, to: destURL.path)
            }
            return (dataWritten, rsrcWritten)

        case .macBinaryIII:
            let binName = baseName.lowercased().hasSuffix(".bin") ? baseName : "\(baseName).bin"
            let destURL = uniqueURL(base: directory.appendingPathComponent(binName, isDirectory: false), overwrite: options.overwriteExisting, isDirectory: false)
            let header = Self.encodeMacBinaryIIIHeader(node: node)

            let fm = FileManager.default
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            guard fm.createFile(atPath: destURL.path, contents: nil) else {
                throw CMDEError.extractionFailed("Unable to create '\(destURL.path)'")
            }
            let fh = try FileHandle(forWritingTo: destURL)
            defer { try? fh.close() }

            try fh.write(contentsOf: header)

            var dataWritten: UInt64 = 0
            if node.dataForkSize > 0 {
                try volume.streamFork(node: node, fork: .data) { chunk in
                    if isCancelled() { throw CMDEError.cancelled }
                    try fh.write(contentsOf: chunk)
                    dataWritten += UInt64(chunk.count)
                    onBytes(UInt64(chunk.count))
                }
                let pad = (128 - Int(dataWritten % 128)) % 128
                if pad > 0 {
                    try fh.write(contentsOf: Data(count: pad))
                }
            }

            var rsrcWritten: UInt64 = 0
            if node.resourceForkSize > 0 {
                try volume.streamFork(node: node, fork: .resource) { chunk in
                    if isCancelled() { throw CMDEError.cancelled }
                    try fh.write(contentsOf: chunk)
                    rsrcWritten += UInt64(chunk.count)
                    onBytes(UInt64(chunk.count))
                }
                let pad = (128 - Int(rsrcWritten % 128)) % 128
                if pad > 0 {
                    try fh.write(contentsOf: Data(count: pad))
                }
            }

            try fh.close()
            if options.preserveTimestamps {
                applyTimestamps(node: node, to: destURL.path)
            }
            return (dataWritten, rsrcWritten)
        }
    }

    private func writeForkToFile(
        node: HFSNode,
        fork: HFSForkType,
        destURL: URL,
        isCancelled: () -> Bool,
        onBytes: (UInt64) -> Void
    ) throws -> UInt64 {
        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        guard fm.createFile(atPath: destURL.path, contents: nil) else {
            throw CMDEError.extractionFailed("Unable to create '\(destURL.path)'")
        }
        let length = fork == .data ? node.dataForkSize : node.resourceForkSize
        guard length > 0 else { return 0 }

        let fh = try FileHandle(forWritingTo: destURL)
        defer { try? fh.close() }

        var written: UInt64 = 0
        try volume.streamFork(node: node, fork: fork) { chunk in
            if isCancelled() { throw CMDEError.cancelled }
            try fh.write(contentsOf: chunk)
            written += UInt64(chunk.count)
            onBytes(UInt64(chunk.count))
        }
        return written
    }

    private func writeNativeResourceFork(_ rsrcData: Data, to fileURL: URL) throws {
        guard !rsrcData.isEmpty else { return }
        if setXattr(path: fileURL.path, name: "com.apple.ResourceFork", data: rsrcData) {
            return
        }
        // Fallback for very large resource forks: write directly to the POSIX namedfork path
        let namedForkURL = URL(fileURLWithPath: fileURL.path + "/..namedfork/rsrc")
        try rsrcData.write(to: namedForkURL)
    }

    private func setXattr(path: String, name: String, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return true }
            return setxattr(path, name, ptr, data.count, 0, 0) == 0
        }
    }

    private func applyTimestamps(node: HFSNode, to path: String) {
        var attrs: [FileAttributeKey: Any] = [:]
        if let cr = node.creationDate {
            attrs[.creationDate] = cr
        }
        if let md = node.modificationDate {
            attrs[.modificationDate] = md
        }
        if !attrs.isEmpty {
            try? FileManager.default.setAttributes(attrs, ofItemAtPath: path)
        }
    }

    private func uniqueURL(base: URL, overwrite: Bool, isDirectory: Bool) -> URL {
        let fm = FileManager.default
        if overwrite || !fm.fileExists(atPath: base.path) {
            return base
        }
        let dir = base.deletingLastPathComponent()
        let stem = base.deletingPathExtension().lastPathComponent
        let ext = base.pathExtension
        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName, isDirectory: isDirectory)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    private func countWork(node: HFSNode, options: ExtractionOptions, isRoot: Bool) -> (files: Int, bytes: UInt64) {
        if !isRoot {
            if !options.includeClassicSystemFiles && node.isClassicSystemMetadata { return (0, 0) }
            if !options.includeInvisibleFiles && node.isInvisible { return (0, 0) }
        }
        if node.isFile {
            let rsrcBytes: UInt64 = (options.format == .dataForkOnly) ? 0 : UInt64(node.resourceForkSize)
            return (1, UInt64(node.dataForkSize) + rsrcBytes)
        }
        var f = 0
        var b: UInt64 = 0
        for child in node.children {
            let sub = countWork(node: child, options: options, isRoot: false)
            f += sub.files
            b += sub.bytes
        }
        return (f, b)
    }

    // MARK: - MacBinary III Encoder

    /// Builds a valid 128-byte MacBinary III header with CRC-16/XMODEM checksum.
    public static func encodeMacBinaryIIIHeader(node: HFSNode) -> Data {
        var header = Data(count: 128)
        header[0] = 0 // old version

        let nameBytes = Array(node.rawMacRomanName.prefix(63))
        header[1] = UInt8(nameBytes.count)
        for (i, b) in nameBytes.enumerated() {
            header[2 + i] = b
        }

        // FInfo fields
        let fi = node.finderInfo.count >= 32 ? node.finderInfo : Data(count: 32)
        // Type (65..68) & Creator (69..72)
        for i in 0 ..< 4 { header[65 + i] = fi[i] }
        for i in 0 ..< 4 { header[69 + i] = fi[4 + i] }

        // Finder flags high byte (73) and low byte (101)
        header[73] = fi[8]
        header[74] = 0
        // Icon position (75..78) & folder ID (79..80)
        for i in 0 ..< 4 { header[75 + i] = fi[10 + i] }
        header[79] = fi[14]
        header[80] = fi[15]

        // Protected flag (81)
        header[81] = node.isLocked ? 1 : 0
        header[82] = 0

        // Data fork length (83..86) & Resource fork length (87..90)
        writeUInt32BE(node.dataForkSize, into: &header, at: 83)
        writeUInt32BE(node.resourceForkSize, into: &header, at: 87)

        // Creation (91..94) & Modification (95..98) dates in HFS 1904 epoch
        writeUInt32BE(node.rawCreationDate, into: &header, at: 91)
        writeUInt32BE(node.rawModificationDate, into: &header, at: 95)

        // Comment length (99..100) = 0
        header[101] = fi[9]

        // MacBinary III signature "mBIN" (102..105)
        header[102] = 0x6D // 'm'
        header[103] = 0x42 // 'B'
        header[104] = 0x49 // 'I'
        header[105] = 0x4E // 'N'

        // Script & extended Finder flags (106..107)
        header[106] = fi[26] // fdScript
        header[107] = fi[25] // fdXFlags

        // Version numbers (122..123)
        header[122] = 130 // MacBinary III
        header[123] = 129 // Minimum reader MacBinary II

        // CRC-16/XMODEM over bytes 0..<124
        let crc = crc16XMODEM(header[0 ..< 124])
        header[124] = UInt8((crc >> 8) & 0xFF)
        header[125] = UInt8(crc & 0xFF)
        header[126] = 0
        header[127] = 0
        return header
    }

    public static func crc16XMODEM(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0 ..< 8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    // MARK: - AppleDouble v2 Encoder (RFC 1740)

    /// Builds a valid RFC 1740 AppleDouble v2 sidecar buffer containing FinderInfo, File Dates Info, and Resource Fork.
    public static func encodeAppleDouble(node: HFSNode, resourceFork: Data) -> Data {
        // AppleDouble epoch is Jan 1, 2000 00:00:00 UTC (946,684,800s after Unix epoch).
        let adEpochFromUnix: TimeInterval = 946_684_800
        func toADDate(_ date: Date?) -> Int32 {
            guard let d = date else { return Int32.min }
            let diff = d.timeIntervalSince1970 - adEpochFromUnix
            if diff < Double(Int32.min) { return Int32.min }
            if diff > Double(Int32.max) { return Int32.max }
            return Int32(diff)
        }

        var datesPayload = Data(capacity: 16)
        BinaryWriter.appendInt32BE(toADDate(node.creationDate), to: &datesPayload)
        BinaryWriter.appendInt32BE(toADDate(node.modificationDate), to: &datesPayload)
        BinaryWriter.appendInt32BE(toADDate(node.backupDate), to: &datesPayload)
        BinaryWriter.appendInt32BE(toADDate(node.modificationDate), to: &datesPayload)

        let finderPayload = node.finderInfo.count == 32 ? node.finderInfo : Data(count: 32)

        var entries: [(id: UInt32, data: Data)] = [
            (9, finderPayload), // Finder Info
            (8, datesPayload)   // File Dates Info
        ]
        if !resourceFork.isEmpty {
            entries.append((2, resourceFork)) // Resource Fork
        }

        let headerSize = 26 + entries.count * 12
        var out = Data(capacity: headerSize + 48 + resourceFork.count)
        BinaryWriter.appendUInt32BE(0x00051607, to: &out) // AppleDouble Magic
        BinaryWriter.appendUInt32BE(0x00020000, to: &out) // Version 2
        out.append(Data(count: 16))                       // Filler
        BinaryWriter.appendUInt16BE(UInt16(entries.count), to: &out)

        var offset = UInt32(headerSize)
        for entry in entries {
            BinaryWriter.appendUInt32BE(entry.id, to: &out)
            BinaryWriter.appendUInt32BE(offset, to: &out)
            BinaryWriter.appendUInt32BE(UInt32(entry.data.count), to: &out)
            offset += UInt32(entry.data.count)
        }
        for entry in entries {
            out.append(entry.data)
        }
        return out
    }

    private static func writeUInt32BE(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset + 0] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }
}
