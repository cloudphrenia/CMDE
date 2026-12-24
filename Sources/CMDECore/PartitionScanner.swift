import Foundation

/// Describes a discovered partition or volume on a disc or disc image.
public struct DiscPartition: Identifiable, Sendable, Equatable {
    public enum Layout: String, Sendable, Equatable {
        case applePartitionMap = "Apple Partition Map"
        case rawVolume = "Raw HFS Volume"
        case hybridISOAndHFS = "Hybrid ISO 9660 + HFS"
    }

    public enum VolumeFormat: String, Sendable, Equatable {
        case hfs = "Classic HFS (Mac OS Standard)"
        case hfsPlusWrapped = "HFS+ (Wrapped in HFS)"
        case hfsPlus = "HFS+ (Mac OS Extended)"
        case iso9660 = "ISO 9660"
        case other = "Other"
    }

    public let id: String
    public let partitionIndex: Int
    public let partitionName: String
    public let partitionType: String
    public let volumeName: String
    public let byteOffset: UInt64
    public let byteLength: UInt64
    public let format: VolumeFormat
    public let layout: Layout

    public var isReadableHFS: Bool {
        format == .hfs
    }
}

/// Summary of scanning a disc or disc image.
public struct DiscScanResult: Sendable {
    public let sourceName: String
    public let rawSectorMode: String?
    public let hasISO9660: Bool
    public let iso9660VolumeID: String?
    public let hasApplePartitionMap: Bool
    public let apmBlockSize: UInt32?
    public let partitions: [DiscPartition]
    public let logicalSource: BlockSource

    public var hfsPartitions: [DiscPartition] {
        partitions.filter { $0.isReadableHFS }
    }

    public var isHybridDisc: Bool {
        hasISO9660 && !hfsPartitions.isEmpty
    }

    public var formatSummary: String {
        if isHybridDisc {
            return "Hybrid ISO 9660 + Classic HFS"
        } else if !hfsPartitions.isEmpty {
            return hasApplePartitionMap ? "Classic HFS (Apple Partition Map)" : "Classic HFS (Raw Image)"
        } else if partitions.contains(where: { $0.format == .hfsPlus || $0.format == .hfsPlusWrapped }) {
            return "HFS+ (Mac OS Extended)"
        } else if hasISO9660 {
            return "ISO 9660 Only (No Classic HFS)"
        }
        return "Unrecognized Disc Format"
    }
}

/// Scans a raw disc device or disc image to locate Classic Mac HFS volumes,
/// handling Apple Partition Maps (512-byte and 2048-byte blocks), Hybrid ISO 9660 + HFS CDs,
/// unpartitioned raw HFS images, and 2352-byte raw CD sector `.bin` images.
public enum PartitionScanner {
    public static func scan(source rawSource: BlockSource) throws -> DiscScanResult {
        // 1. Auto-detect 2352-byte raw CD sectors (.bin / Mode 1 / Mode 2 Form 1)
        let logicalSource: BlockSource
        let rawMode: String?
        if let cdSource = RawCDSectorBlockSource.detect(wrapping: rawSource) {
            logicalSource = cdSource
            rawMode = cdSource.modeDescription
        } else {
            logicalSource = rawSource
            rawMode = nil
        }

        // 2. Check ISO 9660 Primary Volume Descriptor at sector 16 (byte offset 0x8000)
        var hasISO = false
        var isoVolID: String?
        if logicalSource.totalSize >= 0x8800,
           let pvd = try? logicalSource.read(offset: 0x8000, count: 2048),
           pvd.count >= 80,
           pvd[0] == 0x01,
           pvd[1] == 0x43, pvd[2] == 0x44, pvd[3] == 0x30, pvd[4] == 0x30, pvd[5] == 0x31 { // "CD001"
            hasISO = true
            let rawID = pvd[40 ..< 72]
            let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))
            isoVolID = String(data: rawID, encoding: .ascii)?.trimmingCharacters(in: trimSet)
        }

        // 3. Check Apple Partition Map (APM)
        var partitions: [DiscPartition] = []
        var hasAPM = false
        var detectedAPMBlockSize: UInt32?

        if let ddm = try? logicalSource.read(offset: 0, count: 512),
           BinaryReader.readUInt16BE(ddm, at: 0) == 0x4552 { // 'ER' Driver Descriptor Map
            let ddmBlockSize = UInt32(BinaryReader.readUInt16BE(ddm, at: 2) ?? 512)
            let candidateBlockSizes: [UInt32] = ddmBlockSize == 2048 ? [2048, 512] : [ddmBlockSize > 0 ? ddmBlockSize : 512, 2048]
            for blkSize in candidateBlockSizes {
                let found = scanAPM(source: logicalSource, blockSize: blkSize, isHybrid: hasISO)
                if !found.isEmpty {
                    hasAPM = true
                    detectedAPMBlockSize = blkSize
                    partitions.append(contentsOf: found)
                    break
                }
            }
        }

        // Even without a valid 'ER' Driver Descriptor Map, some Toast/hybrid discs have 'PM' at 512 or 2048
        if !hasAPM {
            for blkSize: UInt32 in [512, 2048] {
                let found = scanAPM(source: logicalSource, blockSize: blkSize, isHybrid: hasISO)
                if !found.isEmpty {
                    hasAPM = true
                    detectedAPMBlockSize = blkSize
                    partitions.append(contentsOf: found)
                    break
                }
            }
        }

        // 4. Check for raw / unpartitioned HFS volume at offset 0 (MDB at offset 1024)
        // (Some hybrid discs put raw HFS at offset 0 while ISO 9660 PVD sits at 0x8000!)
        let alreadyHasOffsetZero = partitions.contains { $0.byteOffset == 0 && $0.isReadableHFS }
        if !alreadyHasOffsetZero,
           let probed = probeVolumeHeader(source: logicalSource, offset: 0, length: logicalSource.totalSize) {
            let layout: DiscPartition.Layout = hasISO ? .hybridISOAndHFS : .rawVolume
            partitions.append(DiscPartition(
                id: "raw-0",
                partitionIndex: 0,
                partitionName: probed.volumeName,
                partitionType: probed.format == .hfs ? "Apple_HFS" : "Apple_HFS+",
                volumeName: probed.volumeName,
                byteOffset: 0,
                byteLength: probed.effectiveLength,
                format: probed.format,
                layout: layout
            ))
        }

        return DiscScanResult(
            sourceName: rawSource.displayName,
            rawSectorMode: rawMode,
            hasISO9660: hasISO,
            iso9660VolumeID: isoVolID,
            hasApplePartitionMap: hasAPM,
            apmBlockSize: detectedAPMBlockSize,
            partitions: partitions,
            logicalSource: logicalSource
        )
    }

    private static func scanAPM(source: BlockSource, blockSize: UInt32, isHybrid: Bool) -> [DiscPartition] {
        guard blockSize >= 512, source.totalSize >= UInt64(blockSize) * 2 else { return [] }
        guard let firstEntry = try? source.read(offset: UInt64(blockSize), count: 512),
              BinaryReader.readUInt16BE(firstEntry, at: 0) == 0x504D else { // 'PM'
            return []
        }

        let mapCount = Int(BinaryReader.readUInt32BE(firstEntry, at: 4) ?? 1)
        let safeCount = min(max(mapCount, 1), 128)
        var results: [DiscPartition] = []

        for idx in 0 ..< safeCount {
            let entryOffset = UInt64(idx + 1) * UInt64(blockSize)
            guard entryOffset + 512 <= source.totalSize,
                  let entry = try? source.read(offset: entryOffset, count: 512),
                  BinaryReader.readUInt16BE(entry, at: 0) == 0x504D else {
                break
            }

            let pyStart = UInt64(BinaryReader.readUInt32BE(entry, at: 8) ?? 0)
            let blkCnt = UInt64(BinaryReader.readUInt32BE(entry, at: 12) ?? 0)
            let partName = BinaryReader.readCString(entry, at: 16, maxLength: 32) ?? ""
            let partType = BinaryReader.readCString(entry, at: 48, maxLength: 32) ?? ""

            guard blkCnt > 0 else { continue }

            // Compute partition byte offset and length.
            // Note: on some hybrid CDs, APM is at 512-byte entries but pyStart might be in 512 or 2048-byte units;
            // we try `blockSize` first and verify with MDB probe!
            let candidateOffsets: [(offset: UInt64, length: UInt64)] = {
                var list = [(pyStart * UInt64(blockSize), blkCnt * UInt64(blockSize))]
                if blockSize == 512 {
                    list.append((pyStart * 2048, blkCnt * 2048))
                } else if blockSize == 2048 {
                    list.append((pyStart * 512, blkCnt * 512))
                }
                return list
            }()

            let lowerType = partType.lowercased()
            let isCandidateHFS = lowerType.contains("hfs") || lowerType == "apple_pro" || lowerType == "apple_unix_svr2"

            if isCandidateHFS {
                var matched = false
                for candidate in candidateOffsets {
                    if let probed = probeVolumeHeader(source: source, offset: candidate.offset, length: candidate.length) {
                        let layout: DiscPartition.Layout = isHybrid ? .hybridISOAndHFS : .applePartitionMap
                        results.append(DiscPartition(
                            id: "apm-\(idx)-\(candidate.offset)",
                            partitionIndex: idx,
                            partitionName: partName.isEmpty ? probed.volumeName : partName,
                            partitionType: partType,
                            volumeName: probed.volumeName,
                            byteOffset: candidate.offset,
                            byteLength: min(candidate.length, source.totalSize > candidate.offset ? source.totalSize - candidate.offset : 0),
                            format: probed.format,
                            layout: layout
                        ))
                        matched = true
                        break
                    }
                }
                if !matched {
                    // Record unprobed HFS partition metadata if it couldn't be validated
                    let offset = pyStart * UInt64(blockSize)
                    let length = blkCnt * UInt64(blockSize)
                    if offset < source.totalSize {
                        results.append(DiscPartition(
                            id: "apm-\(idx)-\(offset)",
                            partitionIndex: idx,
                            partitionName: partName,
                            partitionType: partType,
                            volumeName: partName.isEmpty ? "Partition \(idx)" : partName,
                            byteOffset: offset,
                            byteLength: min(length, source.totalSize - offset),
                            format: .other,
                            layout: .applePartitionMap
                        ))
                    }
                }
            }
        }
        return results
    }

    private struct ProbedHeader {
        let format: DiscPartition.VolumeFormat
        let volumeName: String
        let effectiveLength: UInt64
    }

    private static func probeVolumeHeader(source: BlockSource, offset: UInt64, length: UInt64) -> ProbedHeader? {
        guard offset + 1536 <= source.totalSize,
              let header = try? source.read(offset: offset + 1024, count: 512),
              let sig = BinaryReader.readUInt16BE(header, at: 0) else {
            return nil
        }

        if sig == HFSMasterDirectoryBlock.signature {
            if let mdb = try? HFSMasterDirectoryBlock.parse(from: header) {
                let format: DiscPartition.VolumeFormat = mdb.isEmbeddedHFSPlus ? .hfsPlusWrapped : .hfs
                let effectiveLen = min(length, max(mdb.totalVolumeBytes, length))
                return ProbedHeader(format: format, volumeName: mdb.volumeName, effectiveLength: effectiveLen)
            }
        } else if sig == HFSMasterDirectoryBlock.hfsPlusSignature || sig == HFSMasterDirectoryBlock.hfsxSignature {
            return ProbedHeader(format: .hfsPlus, volumeName: "HFS+ Volume", effectiveLength: length)
        }
        return nil
    }
}
