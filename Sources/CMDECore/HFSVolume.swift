import Foundation

/// Lookup key for entries in the HFS Extents Overflow B-Tree.
private struct ExtentOverflowKey: Hashable, Sendable {
    let cnid: UInt32
    let forkType: HFSForkType
}

/// Entry stored per overflow record in the Extents Overflow B-Tree.
private struct ExtentOverflowEntry: Sendable {
    let startFileAllocationBlock: UInt16
    let extents: [HFSExtentDescriptor]
}

/// High-level Classic Mac HFS volume reader.
/// Parses the MDB, Extents Overflow B-Tree, and Catalog B-Tree, and streams file forks.
public final class HFSVolume: @unchecked Sendable {
    public static let rootFolderCNID: UInt32 = 2
    public static let extentsFileCNID: UInt32 = 3
    public static let catalogFileCNID: UInt32 = 4

    public let source: BlockSource
    public let mdb: HFSMasterDirectoryBlock
    public let rootNode: HFSNode
    public let allNodesByCNID: [UInt32: HFSNode]
    public let orphanedNodes: [HFSNode]
    private let overflowExtents: [ExtentOverflowKey: [ExtentOverflowEntry]]

    public init(source: BlockSource) throws {
        self.source = source

        // 1. Read Master Directory Block at offset 1024 (fallback to alternate MDB at end - 1024)
        let primaryData = try source.read(offset: 1024, count: 512)
        let parsedMDB: HFSMasterDirectoryBlock
        do {
            parsedMDB = try HFSMasterDirectoryBlock.parse(from: primaryData)
        } catch let primaryError {
            if source.totalSize >= 2048,
               let altData = try? source.read(offset: source.totalSize - 1024, count: 512),
               let altMDB = try? HFSMasterDirectoryBlock.parse(from: altData) {
                parsedMDB = altMDB
            } else {
                throw primaryError
            }
        }
        self.mdb = parsedMDB

        // 2. Parse Extents Overflow B-Tree (CNID 3)
        // Note: Extents Overflow file itself never overflows its first 3 extents in MDB.
        var overflowMap: [ExtentOverflowKey: [ExtentOverflowEntry]] = [:]
        if parsedMDB.extentsFileSize >= 512 && !parsedMDB.extentsFirstRecord.isEmpty {
            let extExtents = parsedMDB.extentsFirstRecord
            let extFileSize = parsedMDB.extentsFileSize
            if let extReader = try? HFSBTreeReader(readNode: { nodeNum in
                try Self.readLogicalRange(
                    source: source,
                    mdb: parsedMDB,
                    extents: extExtents,
                    logicalOffset: UInt64(nodeNum) * 512,
                    length: 512,
                    fileLogicalLength: UInt64(extFileSize)
                )
            }) {
                try extReader.enumerateLeafRecords { record in
                    guard record.count >= 20 else { return }
                    let keyLen = record[0]
                    guard keyLen == 7 else { return }
                    let fkTypeByte = record[1]
                    guard let fkType = HFSForkType(rawValue: fkTypeByte),
                          let fNum = BinaryReader.readUInt32BE(record, at: 2),
                          let startFABN = BinaryReader.readUInt16BE(record, at: 6) else {
                        return
                    }
                    let exts = HFSExtentDescriptor.parseRecord(from: record, at: 8)
                    if !exts.isEmpty {
                        let key = ExtentOverflowKey(cnid: fNum, forkType: fkType)
                        overflowMap[key, default: []].append(
                            ExtentOverflowEntry(startFileAllocationBlock: startFABN, extents: exts)
                        )
                    }
                }
            }
        }
        // Sort overflow entries per (cnid, fork) by starting file allocation block
        for key in overflowMap.keys {
            overflowMap[key]?.sort { $0.startFileAllocationBlock < $1.startFileAllocationBlock }
        }
        self.overflowExtents = overflowMap

        // 3. Build complete extent list for Catalog B-Tree (CNID 4)
        let catalogExtents = Self.resolveExtents(
            cnid: Self.catalogFileCNID,
            fork: .data,
            firstExtents: parsedMDB.catalogFirstRecord,
            overflowMap: overflowMap
        )

        // 4. Walk Catalog B-Tree leaf nodes to collect every folder and file
        let catalogReader = try HFSBTreeReader { nodeNum in
            try Self.readLogicalRange(
                source: source,
                mdb: parsedMDB,
                extents: catalogExtents,
                logicalOffset: UInt64(nodeNum) * 512,
                length: 512,
                fileLogicalLength: UInt64(parsedMDB.catalogFileSize)
            )
        }

        var nodesByCNID: [UInt32: HFSNode] = [:]
        var childrenByParent: [UInt32: [HFSNode]] = [:]

        try catalogReader.enumerateLeafRecords { record in
            guard let node = Self.parseCatalogLeafRecord(record) else { return }
            nodesByCNID[node.cnid] = node
            if node.cnid != Self.rootFolderCNID {
                childrenByParent[node.parentCNID, default: []].append(node)
            }
        }

        // 5. Assemble directory hierarchy
        let root: HFSNode
        if let existingRoot = nodesByCNID[Self.rootFolderCNID] {
            root = existingRoot
        } else {
            root = HFSNode(
                cnid: Self.rootFolderCNID,
                parentCNID: 1,
                name: parsedMDB.volumeName,
                rawMacRomanName: parsedMDB.rawVolumeName,
                kind: .folder,
                creationDate: parsedMDB.creationDate,
                modificationDate: parsedMDB.modificationDate,
                backupDate: parsedMDB.backupDate,
                rawCreationDate: parsedMDB.rawCreationDate,
                rawModificationDate: parsedMDB.rawModificationDate,
                rawBackupDate: parsedMDB.rawBackupDate,
                finderInfo: Data(count: 32)
            )
            nodesByCNID[Self.rootFolderCNID] = root
        }

        var orphans: [HFSNode] = []
        for (parentID, kids) in childrenByParent {
            let sortedKids = kids.sorted { lhs, rhs in
                if lhs.isFolder != rhs.isFolder {
                    return lhs.isFolder
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            if let parentNode = nodesByCNID[parentID] {
                parentNode.children = sortedKids
            } else {
                orphans.append(contentsOf: sortedKids)
            }
        }

        self.rootNode = root
        self.allNodesByCNID = nodesByCNID
        self.orphanedNodes = orphans
    }

    /// Returns the complete ordered extent list for a node's data or resource fork,
    /// combining the first 3 extents from the catalog record with any Extents Overflow B-Tree records.
    public func fullExtents(for node: HFSNode, fork: HFSForkType) -> [HFSExtentDescriptor] {
        let first = (fork == .data) ? node.dataFirstExtents : node.resourceFirstExtents
        return Self.resolveExtents(cnid: node.cnid, fork: fork, firstExtents: first, overflowMap: overflowExtents)
    }

    /// Reads an entire fork into memory (best for resource forks or modest files).
    public func readForkData(node: HFSNode, fork: HFSForkType) throws -> Data {
        let length = Int(fork == .data ? node.dataForkSize : node.resourceForkSize)
        guard length > 0 else { return Data() }
        var result = Data()
        result.reserveCapacity(length)
        try streamFork(node: node, fork: fork, chunkSize: 256 * 1024) { chunk in
            result.append(chunk)
        }
        return result
    }

    /// Streams a file's data fork or resource fork in chunks, avoiding high memory usage for large media files.
    public func streamFork(
        node: HFSNode,
        fork: HFSForkType,
        chunkSize: Int = 256 * 1024,
        onChunk: (Data) throws -> Void
    ) throws {
        let forkLength = UInt64(fork == .data ? node.dataForkSize : node.resourceForkSize)
        guard forkLength > 0 else { return }

        let extents = fullExtents(for: node, fork: fork)
        let blockSize = UInt64(mdb.allocationBlockSize)
        var remaining = forkLength

        for ext in extents {
            guard remaining > 0 else { break }
            let extBytes = UInt64(ext.blockCount) * blockSize
            let bytesToReadFromExt = min(remaining, extBytes)
            var extOffset: UInt64 = 0
            let extBaseByte = mdb.byteOffset(forAllocationBlock: UInt32(ext.startBlock))

            while extOffset < bytesToReadFromExt {
                let toRead = Int(min(UInt64(chunkSize), bytesToReadFromExt - extOffset))
                let data = try source.read(offset: extBaseByte + extOffset, count: toRead)
                try onChunk(data)
                extOffset += UInt64(toRead)
                remaining -= UInt64(toRead)
            }
        }

        // If a slightly truncated/damaged disc ends short of logical EOF, zero-pad only if needed?
        // Better: throw unexpectedEOF so corruption isn't silently hidden.
        if remaining > 0 {
            throw CMDEError.unexpectedEOF(
                offset: forkLength - remaining,
                expected: Int(min(remaining, UInt64(Int.max))),
                actual: 0
            )
        }
    }

    // MARK: - Internal Helpers

    private static func resolveExtents(
        cnid: UInt32,
        fork: HFSForkType,
        firstExtents: [HFSExtentDescriptor],
        overflowMap: [ExtentOverflowKey: [ExtentOverflowEntry]]
    ) -> [HFSExtentDescriptor] {
        var combined = firstExtents
        let key = ExtentOverflowKey(cnid: cnid, forkType: fork)
        if let entries = overflowMap[key] {
            var currentBlocks: UInt32 = firstExtents.reduce(0) { $0 + UInt32($1.blockCount) }
            for entry in entries {
                if UInt32(entry.startFileAllocationBlock) == currentBlocks {
                    combined.append(contentsOf: entry.extents)
                    currentBlocks += entry.extents.reduce(0) { $0 + UInt32($1.blockCount) }
                } else if UInt32(entry.startFileAllocationBlock) > currentBlocks {
                    // Fallback: append even if there's a numbering discrepancy
                    combined.append(contentsOf: entry.extents)
                    currentBlocks = UInt32(entry.startFileAllocationBlock) + entry.extents.reduce(0) { $0 + UInt32($1.blockCount) }
                }
            }
        }
        return combined
    }

    private static func readLogicalRange(
        source: BlockSource,
        mdb: HFSMasterDirectoryBlock,
        extents: [HFSExtentDescriptor],
        logicalOffset: UInt64,
        length: Int,
        fileLogicalLength: UInt64
    ) throws -> Data {
        guard logicalOffset + UInt64(length) <= max(fileLogicalLength, logicalOffset + UInt64(length)) else {
            throw CMDEError.unexpectedEOF(offset: logicalOffset, expected: length, actual: 0)
        }

        let blockSize = UInt64(mdb.allocationBlockSize)
        var output = Data(capacity: length)
        var remaining = length
        var targetOffset = logicalOffset
        var currentFileOffset: UInt64 = 0

        for ext in extents {
            let extByteLen = UInt64(ext.blockCount) * blockSize
            if targetOffset >= currentFileOffset + extByteLen {
                currentFileOffset += extByteLen
                continue
            }

            let offsetInsideExt = targetOffset - currentFileOffset
            let availableInExt = extByteLen - offsetInsideExt
            let toRead = Int(min(UInt64(remaining), availableInExt))
            let physicalOffset = mdb.byteOffset(forAllocationBlock: UInt32(ext.startBlock)) + offsetInsideExt
            let chunk = try source.read(offset: physicalOffset, count: toRead)
            output.append(chunk)

            remaining -= toRead
            targetOffset += UInt64(toRead)
            currentFileOffset += extByteLen

            if remaining == 0 {
                break
            }
        }

        if remaining > 0 {
            throw CMDEError.unexpectedEOF(offset: logicalOffset, expected: length, actual: output.count)
        }
        return output
    }

    private static func parseCatalogLeafRecord(_ record: Data) -> HFSNode? {
        guard record.count >= 8 else { return nil }
        let keyLen = Int(record[0])
        guard keyLen >= 6 else { return nil }
        guard let parentCNID = BinaryReader.readUInt32BE(record, at: 2) else { return nil }
        guard let nameTuple = BinaryReader.readPascalString(record, at: 6, maxFieldLength: 31) else { return nil }

        // Data record starts at the next even offset after (1 + keyLen)
        let dataOffset = ((1 + keyLen) + 1) & ~1
        guard dataOffset + 2 <= record.count else { return nil }

        let cdrType = record[dataOffset]
        switch cdrType {
        case 0x01:
            // Folder Record (70 bytes)
            guard dataOffset + 54 <= record.count else { return nil }
            guard let dirID = BinaryReader.readUInt32BE(record, at: dataOffset + 6) else { return nil }
            let crDat = BinaryReader.readUInt32BE(record, at: dataOffset + 10) ?? 0
            let mdDat = BinaryReader.readUInt32BE(record, at: dataOffset + 14) ?? 0
            let bkDat = BinaryReader.readUInt32BE(record, at: dataOffset + 18) ?? 0
            let dInfo = BinaryReader.readSlice(record, at: dataOffset + 22, count: 16) ?? Data(count: 16)
            let dxInfo = BinaryReader.readSlice(record, at: dataOffset + 38, count: 16) ?? Data(count: 16)
            var finderInfo = Data(capacity: 32)
            finderInfo.append(dInfo)
            finderInfo.append(dxInfo)
            // DInfo flags are at offset +8 of DInfo (frFlags)
            let flagsRaw = BinaryReader.readUInt16BE(dInfo, at: 8) ?? 0

            return HFSNode(
                cnid: dirID,
                parentCNID: parentCNID,
                name: nameTuple.text,
                rawMacRomanName: nameTuple.raw,
                kind: .folder,
                creationDate: HFSTime.toDate(crDat),
                modificationDate: HFSTime.toDate(mdDat),
                backupDate: HFSTime.toDate(bkDat),
                rawCreationDate: crDat,
                rawModificationDate: mdDat,
                rawBackupDate: bkDat,
                finderInfo: finderInfo,
                finderFlags: HFSFinderFlags(rawValue: flagsRaw)
            )

        case 0x02:
            // File Record (102 bytes)
            guard dataOffset + 98 <= record.count else { return nil }
            let filFlags = record[dataOffset + 2]
            let fInfo = BinaryReader.readSlice(record, at: dataOffset + 4, count: 16) ?? Data(count: 16)
            let fileTypeRaw = BinaryReader.readSlice(fInfo, at: 0, count: 4) ?? Data(count: 4)
            let fileCreatorRaw = BinaryReader.readSlice(fInfo, at: 4, count: 4) ?? Data(count: 4)
            let fdFlags = BinaryReader.readUInt16BE(fInfo, at: 8) ?? 0

            guard let fileID = BinaryReader.readUInt32BE(record, at: dataOffset + 20) else { return nil }
            let dataLgLen = BinaryReader.readUInt32BE(record, at: dataOffset + 26) ?? 0
            let rsrcLgLen = BinaryReader.readUInt32BE(record, at: dataOffset + 36) ?? 0
            let crDat = BinaryReader.readUInt32BE(record, at: dataOffset + 44) ?? 0
            let mdDat = BinaryReader.readUInt32BE(record, at: dataOffset + 48) ?? 0
            let bkDat = BinaryReader.readUInt32BE(record, at: dataOffset + 52) ?? 0
            let fxInfo = BinaryReader.readSlice(record, at: dataOffset + 56, count: 16) ?? Data(count: 16)

            var finderInfo = Data(capacity: 32)
            finderInfo.append(fInfo)
            finderInfo.append(fxInfo)

            let dataExtents = HFSExtentDescriptor.parseRecord(from: record, at: dataOffset + 74)
            let rsrcExtents = HFSExtentDescriptor.parseRecord(from: record, at: dataOffset + 86)

            return HFSNode(
                cnid: fileID,
                parentCNID: parentCNID,
                name: nameTuple.text,
                rawMacRomanName: nameTuple.raw,
                kind: .file,
                creationDate: HFSTime.toDate(crDat),
                modificationDate: HFSTime.toDate(mdDat),
                backupDate: HFSTime.toDate(bkDat),
                rawCreationDate: crDat,
                rawModificationDate: mdDat,
                rawBackupDate: bkDat,
                finderInfo: finderInfo,
                rawFileType: fileTypeRaw,
                rawFileCreator: fileCreatorRaw,
                finderFlags: HFSFinderFlags(rawValue: fdFlags),
                fileFlags: filFlags,
                dataForkSize: dataLgLen,
                resourceForkSize: rsrcLgLen,
                dataFirstExtents: dataExtents,
                resourceFirstExtents: rsrcExtents
            )

        default:
            // 0x03 = Folder Thread, 0x04 = File Thread (not needed when we walk all file/folder records)
            return nil
        }
    }
}
