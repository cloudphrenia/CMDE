import Foundation

/// Classic Mac HFS epoch is January 1, 1904 00:00:00 UTC (2,082,844,800 seconds before Unix epoch).
public enum HFSTime {
    public static let epochOffset: TimeInterval = 2_082_844_800

    public static func toDate(_ hfsSeconds: UInt32) -> Date? {
        guard hfsSeconds != 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(hfsSeconds) - epochOffset)
    }

    public static func fromDate(_ date: Date?) -> UInt32 {
        guard let date = date else { return 0 }
        let secs = date.timeIntervalSince1970 + epochOffset
        guard secs > 0, secs <= Double(UInt32.max) else { return 0 }
        return UInt32(secs)
    }
}

/// Fork type identifier used in HFS Extents Overflow B-Tree and extraction APIs.
public enum HFSForkType: UInt8, Sendable, Hashable {
    case data = 0x00
    case resource = 0xFF
}

/// Single contiguous run of allocation blocks on an HFS volume.
public struct HFSExtentDescriptor: Sendable, Equatable, Hashable {
    public let startBlock: UInt16
    public let blockCount: UInt16

    public init(startBlock: UInt16, blockCount: UInt16) {
        self.startBlock = startBlock
        self.blockCount = blockCount
    }

    public var isEmpty: Bool { blockCount == 0 }

    public static func parseRecord(from data: Data, at offset: Int) -> [HFSExtentDescriptor] {
        var result: [HFSExtentDescriptor] = []
        result.reserveCapacity(3)
        for i in 0 ..< 3 {
            let off = offset + i * 4
            guard let start = BinaryReader.readUInt16BE(data, at: off),
                  let count = BinaryReader.readUInt16BE(data, at: off + 2) else {
                break
            }
            if count > 0 {
                result.append(HFSExtentDescriptor(startBlock: start, blockCount: count))
            }
        }
        return result
    }
}

/// Classic HFS Master Directory Block (MDB), located at offset 1024 of an HFS volume.
public struct HFSMasterDirectoryBlock: Sendable, Equatable {
    public static let signature: UInt16 = 0x4244 // 'BD'
    public static let hfsPlusSignature: UInt16 = 0x482B // 'H+'
    public static let hfsxSignature: UInt16 = 0x4858 // 'HX'

    public let signature: UInt16
    public let creationDate: Date?
    public let modificationDate: Date?
    public let backupDate: Date?
    public let rawCreationDate: UInt32
    public let rawModificationDate: UInt32
    public let rawBackupDate: UInt32
    public let attributes: UInt16
    public let rootFileCount: UInt16
    public let rootDirCount: UInt16
    public let totalFileCount: UInt32
    public let totalDirCount: UInt32
    public let volumeBitmapStart: UInt16
    public let allocationBlockCount: UInt16
    public let allocationBlockSize: UInt32
    public let clumpSize: UInt32
    public let firstAllocationBlockSector: UInt16
    public let nextCNID: UInt32
    public let freeBlocks: UInt16
    public let volumeName: String
    public let rawVolumeName: Data
    public let embeddedSignature: UInt16
    public let embeddedExtent: HFSExtentDescriptor
    public let extentsFileSize: UInt32
    public let extentsFirstRecord: [HFSExtentDescriptor]
    public let catalogFileSize: UInt32
    public let catalogFirstRecord: [HFSExtentDescriptor]

    public var isEmbeddedHFSPlus: Bool {
        embeddedSignature == Self.hfsPlusSignature || embeddedSignature == Self.hfsxSignature
    }

    public var totalVolumeBytes: UInt64 {
        UInt64(firstAllocationBlockSector) * 512 + UInt64(allocationBlockCount) * UInt64(allocationBlockSize) + 1024
    }

    public var usedBytes: UInt64 {
        let usedBlocks = allocationBlockCount >= freeBlocks ? (allocationBlockCount - freeBlocks) : 0
        return UInt64(usedBlocks) * UInt64(allocationBlockSize)
    }

    public var isHardwareLocked: Bool { (attributes & 0x0080) != 0 }
    public var isSoftwareLocked: Bool { (attributes & 0x8000) != 0 }
    public var wasUnmountedCleanly: Bool { (attributes & 0x0100) != 0 }

    /// Byte offset of allocation block `blockIndex` relative to the start of the HFS volume.
    public func byteOffset(forAllocationBlock blockIndex: UInt32) -> UInt64 {
        UInt64(firstAllocationBlockSector) * 512 + UInt64(blockIndex) * UInt64(allocationBlockSize)
    }

    public static func parse(from data: Data) throws -> HFSMasterDirectoryBlock {
        guard data.count >= 162 else {
            throw CMDEError.invalidHFSHeader("MDB buffer too short (\(data.count) bytes)")
        }
        guard let sig = BinaryReader.readUInt16BE(data, at: 0x00) else {
            throw CMDEError.invalidHFSHeader("Missing signature")
        }
        if sig == Self.hfsPlusSignature || sig == Self.hfsxSignature {
            throw CMDEError.unsupportedVolumeFormat("This volume is HFS+ / Mac OS Extended (not Classic HFS). Modern macOS can mount HFS+ natively in Finder.")
        }
        guard sig == Self.signature else {
            throw CMDEError.invalidHFSHeader(String(format: "Unexpected signature 0x%04X (expected 0x4244 'BD')", sig))
        }

        let crDat = BinaryReader.readUInt32BE(data, at: 0x02) ?? 0
        let lsMod = BinaryReader.readUInt32BE(data, at: 0x06) ?? 0
        let atrb = BinaryReader.readUInt16BE(data, at: 0x0A) ?? 0
        let nmFls = BinaryReader.readUInt16BE(data, at: 0x0C) ?? 0
        let vbmSt = BinaryReader.readUInt16BE(data, at: 0x0E) ?? 3
        let nmAlBlks = BinaryReader.readUInt16BE(data, at: 0x12) ?? 0
        let alBlkSiz = BinaryReader.readUInt32BE(data, at: 0x14) ?? 0
        let clpSiz = BinaryReader.readUInt32BE(data, at: 0x18) ?? 0
        let alBlSt = BinaryReader.readUInt16BE(data, at: 0x1C) ?? 0
        let nxtCNID = BinaryReader.readUInt32BE(data, at: 0x1E) ?? 16
        let freeBks = BinaryReader.readUInt16BE(data, at: 0x22) ?? 0

        guard alBlkSiz >= 512, alBlkSiz % 512 == 0 else {
            throw CMDEError.invalidHFSHeader("Invalid allocation block size \(alBlkSiz)")
        }
        guard nmAlBlks > 0 else {
            throw CMDEError.invalidHFSHeader("Volume reports 0 allocation blocks")
        }

        guard let vn = BinaryReader.readPascalString(data, at: 0x24, maxFieldLength: 27) else {
            throw CMDEError.invalidHFSHeader("Corrupt volume name")
        }

        let bkUp = BinaryReader.readUInt32BE(data, at: 0x40) ?? 0
        let nmRtDirs = BinaryReader.readUInt16BE(data, at: 0x52) ?? 0
        let filCnt = BinaryReader.readUInt32BE(data, at: 0x54) ?? 0
        let dirCnt = BinaryReader.readUInt32BE(data, at: 0x58) ?? 0

        let embedSig = BinaryReader.readUInt16BE(data, at: 0x7C) ?? 0
        let embedStart = BinaryReader.readUInt16BE(data, at: 0x7E) ?? 0
        let embedCount = BinaryReader.readUInt16BE(data, at: 0x80) ?? 0

        let xtFlSize = BinaryReader.readUInt32BE(data, at: 0x82) ?? 0
        let xtExt = HFSExtentDescriptor.parseRecord(from: data, at: 0x86)
        let ctFlSize = BinaryReader.readUInt32BE(data, at: 0x92) ?? 0
        let ctExt = HFSExtentDescriptor.parseRecord(from: data, at: 0x96)

        return HFSMasterDirectoryBlock(
            signature: sig,
            creationDate: HFSTime.toDate(crDat),
            modificationDate: HFSTime.toDate(lsMod),
            backupDate: HFSTime.toDate(bkUp),
            rawCreationDate: crDat,
            rawModificationDate: lsMod,
            rawBackupDate: bkUp,
            attributes: atrb,
            rootFileCount: nmFls,
            rootDirCount: nmRtDirs,
            totalFileCount: filCnt,
            totalDirCount: dirCnt,
            volumeBitmapStart: vbmSt,
            allocationBlockCount: nmAlBlks,
            allocationBlockSize: alBlkSiz,
            clumpSize: clpSiz,
            firstAllocationBlockSector: alBlSt,
            nextCNID: nxtCNID,
            freeBlocks: freeBks,
            volumeName: vn.text,
            rawVolumeName: vn.raw,
            embeddedSignature: embedSig,
            embeddedExtent: HFSExtentDescriptor(startBlock: embedStart, blockCount: embedCount),
            extentsFileSize: xtFlSize,
            extentsFirstRecord: xtExt,
            catalogFileSize: ctFlSize,
            catalogFirstRecord: ctExt
        )
    }
}

/// Classic Finder Flags bitmask constants.
public struct HFSFinderFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let isOnDesk         = HFSFinderFlags(rawValue: 0x0001)
    public static let isShared         = HFSFinderFlags(rawValue: 0x0040)
    public static let hasNoINITs       = HFSFinderFlags(rawValue: 0x0080)
    public static let hasBeenInited    = HFSFinderFlags(rawValue: 0x0100)
    public static let hasCustomIcon    = HFSFinderFlags(rawValue: 0x0400)
    public static let isStationery     = HFSFinderFlags(rawValue: 0x0800)
    public static let nameLocked       = HFSFinderFlags(rawValue: 0x1000)
    public static let hasBundle        = HFSFinderFlags(rawValue: 0x2000)
    public static let isInvisible      = HFSFinderFlags(rawValue: 0x4000)
    public static let isAlias          = HFSFinderFlags(rawValue: 0x8000)

    public var labels: [String] {
        var out: [String] = []
        if contains(.isInvisible) { out.append("Invisible") }
        if contains(.isAlias) { out.append("Alias") }
        if contains(.hasBundle) { out.append("Has Bundle") }
        if contains(.hasCustomIcon) { out.append("Custom Icon") }
        if contains(.isStationery) { out.append("Stationery") }
        if contains(.nameLocked) { out.append("Name Locked") }
        if contains(.hasBeenInited) { out.append("Inited") }
        if contains(.isShared) { out.append("Shared") }
        return out
    }
}

/// Represents a file or folder in an HFS volume's catalog hierarchy.
public final class HFSNode: Identifiable, @unchecked Sendable {
    public enum Kind: Sendable, Equatable {
        case folder
        case file
    }

    public var id: UInt32 { cnid }
    public let cnid: UInt32
    public let parentCNID: UInt32
    public let name: String
    public let rawMacRomanName: Data
    public let kind: Kind

    public let creationDate: Date?
    public let modificationDate: Date?
    public let backupDate: Date?
    public let rawCreationDate: UInt32
    public let rawModificationDate: UInt32
    public let rawBackupDate: UInt32

    /// 32-byte `com.apple.FinderInfo` (16 bytes FInfo/DInfo + 16 bytes FXInfo/DXInfo).
    public let finderInfo: Data
    public let rawFileType: Data
    public let rawFileCreator: Data
    public let fileType: String
    public let fileCreator: String
    public let finderFlags: HFSFinderFlags
    public let fileFlags: UInt8

    public let dataForkSize: UInt32
    public let resourceForkSize: UInt32
    public let dataFirstExtents: [HFSExtentDescriptor]
    public let resourceFirstExtents: [HFSExtentDescriptor]

    public var children: [HFSNode]

    public var isFolder: Bool { kind == .folder }
    public var isFile: Bool { kind == .file }
    public var isLocked: Bool { (fileFlags & 0x01) != 0 }
    public var isInvisible: Bool { finderFlags.contains(.isInvisible) }
    public var isAlias: Bool { finderFlags.contains(.isAlias) }
    public var isApplication: Bool { fileType == "APPL" }
    public var totalSize: UInt64 { UInt64(dataForkSize) + UInt64(resourceForkSize) }

    /// Classic invisible system metadata files that typically aren't needed unless explicitly requested.
    public var isClassicSystemMetadata: Bool {
        if name == "Desktop DB" || name == "Desktop DF" || name == "Desktop" || name == "Icon\r" {
            return isInvisible || fileType == "BTFL" || fileType == "DTFL" || fileType == "FNDR" || name == "Icon\r"
        }
        return false
    }

    public init(
        cnid: UInt32,
        parentCNID: UInt32,
        name: String,
        rawMacRomanName: Data,
        kind: Kind,
        creationDate: Date?,
        modificationDate: Date?,
        backupDate: Date?,
        rawCreationDate: UInt32,
        rawModificationDate: UInt32,
        rawBackupDate: UInt32,
        finderInfo: Data,
        rawFileType: Data = Data(count: 4),
        rawFileCreator: Data = Data(count: 4),
        finderFlags: HFSFinderFlags = [],
        fileFlags: UInt8 = 0,
        dataForkSize: UInt32 = 0,
        resourceForkSize: UInt32 = 0,
        dataFirstExtents: [HFSExtentDescriptor] = [],
        resourceFirstExtents: [HFSExtentDescriptor] = [],
        children: [HFSNode] = []
    ) {
        self.cnid = cnid
        self.parentCNID = parentCNID
        self.name = name
        self.rawMacRomanName = rawMacRomanName
        self.kind = kind
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.backupDate = backupDate
        self.rawCreationDate = rawCreationDate
        self.rawModificationDate = rawModificationDate
        self.rawBackupDate = rawBackupDate
        self.finderInfo = finderInfo
        self.rawFileType = rawFileType
        self.rawFileCreator = rawFileCreator
        self.fileType = BinaryReader.formatOSType(rawFileType)
        self.fileCreator = BinaryReader.formatOSType(rawFileCreator)
        self.finderFlags = finderFlags
        self.fileFlags = fileFlags
        self.dataForkSize = dataForkSize
        self.resourceForkSize = resourceForkSize
        self.dataFirstExtents = dataFirstExtents
        self.resourceFirstExtents = resourceFirstExtents
        self.children = children
    }

    /// Recursively computes file count, folder count, and total fork byte counts under this node.
    public func subtreeStats(includeHidden: Bool = true) -> (files: Int, folders: Int, dataBytes: UInt64, resourceBytes: UInt64) {
        if isFile {
            if !includeHidden && isInvisible {
                return (0, 0, 0, 0)
            }
            return (1, 0, UInt64(dataForkSize), UInt64(resourceForkSize))
        }
        var files = 0
        var folders = 0
        var dataBytes: UInt64 = 0
        var resourceBytes: UInt64 = 0
        for child in children {
            if !includeHidden && child.isInvisible { continue }
            if child.isFolder { folders += 1 }
            let sub = child.subtreeStats(includeHidden: includeHidden)
            files += sub.files
            folders += sub.folders
            dataBytes += sub.dataBytes
            resourceBytes += sub.resourceBytes
        }
        return (files, folders, dataBytes, resourceBytes)
    }

    /// Flattens descendants matching an optional search query.
    public func matchingNodes(query: String, includeHidden: Bool) -> [(node: HFSNode, path: String)] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [(HFSNode, String)] = []

        func walk(_ node: HFSNode, prefix: String) {
            for child in node.children {
                if !includeHidden && child.isInvisible { continue }
                let fullPath = prefix.isEmpty ? child.name : "\(prefix)/\(child.name)"
                if trimmed.isEmpty
                    || child.name.lowercased().contains(trimmed)
                    || child.fileType.lowercased().contains(trimmed)
                    || child.fileCreator.lowercased().contains(trimmed) {
                    results.append((child, fullPath))
                }
                if child.isFolder {
                    walk(child, prefix: fullPath)
                }
            }
        }
        walk(self, prefix: "")
        return results
    }
}
