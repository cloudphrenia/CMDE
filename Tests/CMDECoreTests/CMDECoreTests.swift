import XCTest
import Darwin
@testable import CMDECore

final class CMDECoreTests: XCTestCase {

    // MARK: - MacRoman & Filename Sanitization

    func testMacRomanDecodeAndEncode() {
        // Test classic Mac symbols: ™ (0xAA), © (0xA9), ® (0xA8), é (0x8E), • (0xA5),  (0xF0)
        let bytes = Data([0x4D, 0x61, 0x63, 0xAA, 0x20, 0xA9, 0xA8, 0x8E, 0xA5, 0xF0])
        let decoded = MacRoman.decode(bytes)
        XCTAssertEqual(decoded, "Mac™ ©®é•\u{F8FF}")
        XCTAssertEqual(MacRoman.encode(decoded), bytes)
    }

    func testFilenameSanitization() {
        XCTAssertEqual(MacRoman.sanitizeFilenameForPOSIX("Read Me 1/2"), "Read Me 1:2")
        XCTAssertEqual(MacRoman.sanitizeFilenameForPOSIX("Read Me 1/2", preserveFinderSlashAsColon: false), "Read Me 1-2")
        XCTAssertEqual(MacRoman.sanitizeFilenameForPOSIX(".."), "_..")
        XCTAssertEqual(MacRoman.sanitizeFilenameForPOSIX("."), "_.")
        XCTAssertEqual(MacRoman.sanitizeFilenameForPOSIX(""), "_unnamed")
    }

    // MARK: - Synthetic HFS Volume Builder

    /// Builds a valid Classic HFS volume in memory containing:
    /// - Root folder "Classic Test™" (CNID 2)
    /// - Folder "Games" (CNID 16)
    ///   - File "Fragmented.dat" (CNID 17): 5 separate non-contiguous extents (tests Extents Overflow B-Tree!) + resource fork
    /// - File "Read Me 1/2" (CNID 18): Type 'TEXT', Creator 'ttxt', data + resource fork
    private func buildSyntheticHFSVolume() -> (
        image: Data,
        fragmentedData: Data,
        fragmentedRsrc: Data,
        readmeData: Data,
        readmeRsrc: Data
    ) {
        let blockSize = 512
        let alBlSt = 4 // Allocation blocks start at byte 4 * 512 = 2048
        let totalAllocBlocks = 32
        let totalImageBytes = (alBlSt + totalAllocBlocks + 2) * blockSize
        var img = Data(count: totalImageBytes)

        // Helper to write big-endian integers into `img`
        func putU16(_ val: UInt16, at off: Int) {
            img[off] = UInt8((val >> 8) & 0xFF)
            img[off + 1] = UInt8(val & 0xFF)
        }
        func putU32(_ val: UInt32, at off: Int) {
            img[off] = UInt8((val >> 24) & 0xFF)
            img[off + 1] = UInt8((val >> 16) & 0xFF)
            img[off + 2] = UInt8((val >> 8) & 0xFF)
            img[off + 3] = UInt8(val & 0xFF)
        }
        func putBytes(_ bytes: Data, at off: Int) {
            img.replaceSubrange(off ..< (off + bytes.count), with: bytes)
        }
        func allocOffset(_ block: Int) -> Int {
            (alBlSt + block) * blockSize
        }

        // Layout of allocation blocks (each 512 bytes):
        // Block 0-1: Extents Overflow B-Tree (2 nodes: node 0 header, node 1 leaf)
        // Block 2-3: Catalog B-Tree (2 nodes: node 0 header, node 1 leaf)
        // Blocks 5, 7, 9, 11, 13: 5 non-contiguous extents for Fragmented.dat (total 2200 bytes)
        // Block 15: Resource fork for Fragmented.dat (123 bytes)
        // Block 18: Data fork for Read Me 1/2
        // Block 19: Resource fork for Read Me 1/2

        var fragmentedData = Data(count: 2200)
        for i in 0 ..< 2200 { fragmentedData[i] = UInt8((i * 37 + 13) & 0xFF) }
        let fragBlocks = [5, 7, 9, 11, 13]
        for (idx, blk) in fragBlocks.enumerated() {
            let start = idx * 512
            let end = min(start + 512, fragmentedData.count)
            putBytes(fragmentedData[start ..< end], at: allocOffset(blk))
        }

        let fragmentedRsrc = Data("RSRC-HEADER-CLASSIC-GAME-DATA-1234567890!".utf8)
        putBytes(fragmentedRsrc, at: allocOffset(15))

        let readmeData = Data("Welcome to Classic Mac Disc Extractor!".utf8)
        putBytes(readmeData, at: allocOffset(18))

        let readmeRsrc = Data([0x00, 0x00, 0x01, 0x00, 0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE])
        putBytes(readmeRsrc, at: allocOffset(19))

        // 1. Write MDB at offset 1024
        let mdbOff = 1024
        putU16(0x4244, at: mdbOff + 0x00) // 'BD'
        let sampleHFSDate: UInt32 = 3_000_000_000 // ~1999
        putU32(sampleHFSDate, at: mdbOff + 0x02)
        putU32(sampleHFSDate + 3600, at: mdbOff + 0x06)
        putU16(0x0100, at: mdbOff + 0x0A) // unmounted cleanly
        putU16(1, at: mdbOff + 0x0C) // root files
        putU16(3, at: mdbOff + 0x0E) // VBM start
        putU16(UInt16(totalAllocBlocks), at: mdbOff + 0x12)
        putU32(UInt32(blockSize), at: mdbOff + 0x14)
        putU32(UInt32(blockSize), at: mdbOff + 0x18)
        putU16(UInt16(alBlSt), at: mdbOff + 0x1C)
        putU32(25, at: mdbOff + 0x1E) // nxtCNID
        putU16(10, at: mdbOff + 0x22) // freeBks
        let volNameRaw = MacRoman.encode("Classic Test™")
        img[mdbOff + 0x24] = UInt8(volNameRaw.count)
        putBytes(volNameRaw, at: mdbOff + 0x25)
        putU16(1, at: mdbOff + 0x52) // root dirs
        putU32(2, at: mdbOff + 0x54) // total files
        putU32(1, at: mdbOff + 0x58) // total dirs

        // Extents file: 1024 bytes, starts at block 0, count 2
        putU32(1024, at: mdbOff + 0x82)
        putU16(0, at: mdbOff + 0x86)
        putU16(2, at: mdbOff + 0x88)

        // Catalog file: 1024 bytes, starts at block 2, count 2
        putU32(1024, at: mdbOff + 0x92)
        putU16(2, at: mdbOff + 0x96)
        putU16(2, at: mdbOff + 0x98)

        // Helper to build a B-Tree Header Node (512 bytes)
        func buildHeaderNode(leafRecs: UInt32, keyLen: UInt16, totalNodes: UInt32) -> Data {
            var node = Data(count: 512)
            node[8] = 0x01 // ndHdrNode
            node[10] = 0; node[11] = 3 // 3 records
            // Header record at offset 14
            var hdr = Data()
            BinaryWriter.appendUInt16BE(1, to: &hdr) // depth
            BinaryWriter.appendUInt32BE(1, to: &hdr) // root
            BinaryWriter.appendUInt32BE(leafRecs, to: &hdr)
            BinaryWriter.appendUInt32BE(1, to: &hdr) // firstLeafNode
            BinaryWriter.appendUInt32BE(1, to: &hdr) // lastLeafNode
            BinaryWriter.appendUInt16BE(512, to: &hdr) // nodeSize
            BinaryWriter.appendUInt16BE(keyLen, to: &hdr)
            BinaryWriter.appendUInt32BE(totalNodes, to: &hdr)
            BinaryWriter.appendUInt32BE(0, to: &hdr) // freeNodes
            node.replaceSubrange(14 ..< (14 + hdr.count), with: hdr)
            return node
        }

        // Helper to build a B-Tree Leaf Node (512 bytes)
        func buildLeafNode(records: [Data]) -> Data {
            var node = Data(count: 512)
            node[8] = 0xFF // ndLeafNode
            node[9] = 1    // height
            node[10] = UInt8((records.count >> 8) & 0xFF)
            node[11] = UInt8(records.count & 0xFF)

            var cursor = 14
            var offsets: [UInt16] = []
            for rec in records {
                offsets.append(UInt16(cursor))
                node.replaceSubrange(cursor ..< (cursor + rec.count), with: rec)
                cursor += rec.count
            }
            offsets.append(UInt16(cursor)) // free space offset

            for (i, off) in offsets.enumerated() {
                let pos = 512 - 2 * (i + 1)
                node[pos] = UInt8((off >> 8) & 0xFF)
                node[pos + 1] = UInt8(off & 0xFF)
            }
            return node
        }

        // 2. Extents Overflow B-Tree: overflow record for CNID 17, data fork, startFABN = 3 -> blocks [11, 13]
        var extRec = Data()
        extRec.append(7)    // xkrKeyLen
        extRec.append(0x00) // data fork
        BinaryWriter.appendUInt32BE(17, to: &extRec) // CNID
        BinaryWriter.appendUInt16BE(3, to: &extRec)  // startFABN = 3 (after first 3 extents of 1 block each)
        BinaryWriter.appendUInt16BE(11, to: &extRec); BinaryWriter.appendUInt16BE(1, to: &extRec)
        BinaryWriter.appendUInt16BE(13, to: &extRec); BinaryWriter.appendUInt16BE(1, to: &extRec)
        BinaryWriter.appendUInt16BE(0, to: &extRec);  BinaryWriter.appendUInt16BE(0, to: &extRec)

        putBytes(buildHeaderNode(leafRecs: 1, keyLen: 7, totalNodes: 2), at: allocOffset(0))
        putBytes(buildLeafNode(records: [extRec]), at: allocOffset(1))

        // 3. Catalog B-Tree records
        func buildFolderRecord(parentID: UInt32, dirID: UInt32, name: String) -> Data {
            let rawName = MacRoman.encode(name)
            var rec = Data()
            let keyLen = UInt8(6 + rawName.count)
            rec.append(keyLen)
            rec.append(0)
            BinaryWriter.appendUInt32BE(parentID, to: &rec)
            rec.append(UInt8(rawName.count))
            rec.append(rawName)
            if rec.count % 2 != 0 { rec.append(0) }

            var body = Data(count: 70)
            body[0] = 0x01 // folder
            body[6] = UInt8((dirID >> 24) & 0xFF)
            body[7] = UInt8((dirID >> 16) & 0xFF)
            body[8] = UInt8((dirID >> 8) & 0xFF)
            body[9] = UInt8(dirID & 0xFF)
            for (off, val) in [(10, sampleHFSDate), (14, sampleHFSDate + 60)] {
                body[off] = UInt8((val >> 24) & 0xFF)
                body[off + 1] = UInt8((val >> 16) & 0xFF)
                body[off + 2] = UInt8((val >> 8) & 0xFF)
                body[off + 3] = UInt8(val & 0xFF)
            }
            rec.append(body)
            return rec
        }

        func buildFileRecord(
            parentID: UInt32,
            fileID: UInt32,
            name: String,
            type: String,
            creator: String,
            flags: UInt16,
            dataLen: UInt32,
            rsrcLen: UInt32,
            dataExts: [(UInt16, UInt16)],
            rsrcExts: [(UInt16, UInt16)]
        ) -> Data {
            let rawName = MacRoman.encode(name)
            var rec = Data()
            rec.append(UInt8(6 + rawName.count))
            rec.append(0)
            BinaryWriter.appendUInt32BE(parentID, to: &rec)
            rec.append(UInt8(rawName.count))
            rec.append(rawName)
            if rec.count % 2 != 0 { rec.append(0) }

            var body = Data(count: 102)
            body[0] = 0x02 // file
            let typeBytes = Array(type.utf8.prefix(4))
            let creatorBytes = Array(creator.utf8.prefix(4))
            for i in 0 ..< 4 { body[4 + i] = typeBytes[i] }
            for i in 0 ..< 4 { body[8 + i] = creatorBytes[i] }
            body[12] = UInt8((flags >> 8) & 0xFF)
            body[13] = UInt8(flags & 0xFF)

            func write32(_ v: UInt32, at o: Int) {
                body[o] = UInt8((v >> 24) & 0xFF)
                body[o + 1] = UInt8((v >> 16) & 0xFF)
                body[o + 2] = UInt8((v >> 8) & 0xFF)
                body[o + 3] = UInt8(v & 0xFF)
            }
            func write16(_ v: UInt16, at o: Int) {
                body[o] = UInt8((v >> 8) & 0xFF)
                body[o + 1] = UInt8(v & 0xFF)
            }

            write32(fileID, at: 20)
            write32(dataLen, at: 26)
            write32(dataLen, at: 30)
            write32(rsrcLen, at: 36)
            write32(rsrcLen, at: 40)
            write32(sampleHFSDate, at: 44)
            write32(sampleHFSDate + 120, at: 48)

            for (idx, ext) in dataExts.prefix(3).enumerated() {
                write16(ext.0, at: 74 + idx * 4)
                write16(ext.1, at: 76 + idx * 4)
            }
            for (idx, ext) in rsrcExts.prefix(3).enumerated() {
                write16(ext.0, at: 86 + idx * 4)
                write16(ext.1, at: 88 + idx * 4)
            }
            rec.append(body)
            return rec
        }

        let catRecords = [
            buildFolderRecord(parentID: 1, dirID: 2, name: "Classic Test™"),
            buildFolderRecord(parentID: 2, dirID: 16, name: "Games"),
            buildFileRecord(
                parentID: 2, fileID: 18, name: "Read Me 1/2",
                type: "TEXT", creator: "ttxt", flags: 0x0100,
                dataLen: UInt32(readmeData.count), rsrcLen: UInt32(readmeRsrc.count),
                dataExts: [(18, 1)], rsrcExts: [(19, 1)]
            ),
            buildFileRecord(
                parentID: 16, fileID: 17, name: "Fragmented.dat",
                type: "APPL", creator: "GAME", flags: 0x2100,
                dataLen: UInt32(fragmentedData.count), rsrcLen: UInt32(fragmentedRsrc.count),
                dataExts: [(5, 1), (7, 1), (9, 1)],
                rsrcExts: [(15, 1)]
            )
        ]

        putBytes(buildHeaderNode(leafRecs: UInt32(catRecords.count), keyLen: 37, totalNodes: 2), at: allocOffset(2))
        putBytes(buildLeafNode(records: catRecords), at: allocOffset(3))

        return (img, fragmentedData, fragmentedRsrc, readmeData, readmeRsrc)
    }

    // MARK: - Core Volume, Overflow Extents, & Extraction Tests

    func testSyntheticHFSVolumeAndAllExtractionFormats() throws {
        let fixture = buildSyntheticHFSVolume()
        let source = DataBlockSource(data: fixture.image, displayName: "Synthetic.dsk")
        let scan = try PartitionScanner.scan(source: source)

        XCTAssertEqual(scan.hfsPartitions.count, 1)
        XCTAssertEqual(scan.hfsPartitions[0].volumeName, "Classic Test™")
        XCTAssertFalse(scan.isHybridDisc)

        let vol = try HFSVolume(source: source)
        XCTAssertEqual(vol.mdb.volumeName, "Classic Test™")
        XCTAssertEqual(vol.rootNode.children.count, 2)

        let gamesFolder = try XCTUnwrap(vol.rootNode.children.first { $0.name == "Games" })
        let fragFile = try XCTUnwrap(gamesFolder.children.first { $0.name == "Fragmented.dat" })
        let readmeFile = try XCTUnwrap(vol.rootNode.children.first { $0.name == "Read Me 1/2" })

        // Verify 5-extent overflow file reassembles byte-for-byte
        XCTAssertEqual(vol.fullExtents(for: fragFile, fork: .data).count, 5)
        XCTAssertEqual(try vol.readForkData(node: fragFile, fork: .data), fixture.fragmentedData)
        XCTAssertEqual(try vol.readForkData(node: fragFile, fork: .resource), fixture.fragmentedRsrc)
        XCTAssertEqual(fragFile.fileType, "APPL")
        XCTAssertEqual(fragFile.fileCreator, "GAME")
        XCTAssertTrue(fragFile.finderFlags.contains(.hasBundle))

        XCTAssertEqual(try vol.readForkData(node: readmeFile, fork: .data), fixture.readmeData)
        XCTAssertEqual(try vol.readForkData(node: readmeFile, fork: .resource), fixture.readmeRsrc)

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("cmde-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let extractor = HFSExtractor(volume: vol)

        // 1. Native macOS extraction (verify data fork, com.apple.ResourceFork, com.apple.FinderInfo)
        let nativeDir = tempRoot.appendingPathComponent("native")
        let nativeSummary = try extractor.extract(
            nodes: [vol.rootNode],
            to: nativeDir,
            options: ExtractionOptions(format: .nativeMacOS, createRootVolumeFolder: false)
        )
        XCTAssertEqual(nativeSummary.filesExtracted, 2)
        XCTAssertEqual(nativeSummary.foldersCreated, 1)
        XCTAssertTrue(nativeSummary.warnings.isEmpty)

        let extractedFrag = nativeDir.appendingPathComponent("Games/Fragmented.dat")
        XCTAssertEqual(try Data(contentsOf: extractedFrag), fixture.fragmentedData)

        // Read back com.apple.ResourceFork xattr
        let rsrcSize = getxattr(extractedFrag.path, "com.apple.ResourceFork", nil, 0, 0, 0)
        XCTAssertEqual(rsrcSize, fixture.fragmentedRsrc.count)
        var rsrcBuf = Data(count: rsrcSize)
        _ = rsrcBuf.withUnsafeMutableBytes { getxattr(extractedFrag.path, "com.apple.ResourceFork", $0.baseAddress, rsrcSize, 0, 0) }
        XCTAssertEqual(rsrcBuf, fixture.fragmentedRsrc)

        // Read back com.apple.FinderInfo xattr
        var fiBuf = Data(count: 32)
        let fiSize = fiBuf.withUnsafeMutableBytes { getxattr(extractedFrag.path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
        XCTAssertEqual(fiSize, 32)
        XCTAssertEqual(String(data: fiBuf[0 ..< 4], encoding: .ascii), "APPL")
        XCTAssertEqual(String(data: fiBuf[4 ..< 8], encoding: .ascii), "GAME")

        // Verify slash-in-filename was safely translated to colon on POSIX
        let extractedReadme = nativeDir.appendingPathComponent("Read Me 1:2")
        XCTAssertEqual(try Data(contentsOf: extractedReadme), fixture.readmeData)

        // 2. MacBinary III extraction
        let mbDir = tempRoot.appendingPathComponent("macbinary")
        let mbSummary = try extractor.extract(
            nodes: [vol.rootNode],
            to: mbDir,
            options: ExtractionOptions(format: .macBinaryIII, createRootVolumeFolder: false)
        )
        XCTAssertEqual(mbSummary.filesExtracted, 2)
        let mbData = try Data(contentsOf: mbDir.appendingPathComponent("Games/Fragmented.dat.bin"))
        XCTAssertEqual(String(data: mbData[102 ..< 106], encoding: .ascii), "mBIN")
        XCTAssertEqual(mbData[122], 130)
        // Verify CRC-16
        let storedCRC = BinaryReader.readUInt16BE(mbData, at: 124)
        XCTAssertEqual(storedCRC, HFSExtractor.crc16XMODEM(mbData[0 ..< 124]))
        // Verify data fork and padded resource fork inside MacBinary
        let dataEnd = 128 + fixture.fragmentedData.count
        XCTAssertEqual(Data(mbData[128 ..< dataEnd]), fixture.fragmentedData)
        let rsrcStart = 128 + ((fixture.fragmentedData.count + 127) / 128) * 128
        XCTAssertEqual(Data(mbData[rsrcStart ..< (rsrcStart + fixture.fragmentedRsrc.count)]), fixture.fragmentedRsrc)

        // 3. AppleDouble extraction
        let adDir = tempRoot.appendingPathComponent("appledouble")
        let adSummary = try extractor.extract(
            nodes: [vol.rootNode],
            to: adDir,
            options: ExtractionOptions(format: .appleDouble, createRootVolumeFolder: false)
        )
        XCTAssertEqual(adSummary.filesExtracted, 2)
        let adSidecar = try Data(contentsOf: adDir.appendingPathComponent("Games/._Fragmented.dat"))
        XCTAssertEqual(BinaryReader.readUInt32BE(adSidecar, at: 0), 0x00051607)
        XCTAssertEqual(BinaryReader.readUInt32BE(adSidecar, at: 4), 0x00020000)
        XCTAssertEqual(BinaryReader.readUInt16BE(adSidecar, at: 24), 3) // FinderInfo + Dates + ResourceFork
    }

    // MARK: - Hybrid ISO 9660 + APM + Raw 2352-byte CD Sector Detection

    func testHybridAPMAndRaw2352CDSectors() throws {
        let fixture = buildSyntheticHFSVolume()
        let hfsStartBlock = 128 // 128 * 512 = 65536 (0x10000), after ISO 9660 PVD at 0x8000!
        let hfsByteOffset = hfsStartBlock * 512
        let logicalSize = max(hfsByteOffset + fixture.image.count, 0x10000 + fixture.image.count)
        let paddedLogicalSize = ((logicalSize + 2047) / 2048) * 2048
        var hybridDisc = Data(count: paddedLogicalSize)

        // Driver Descriptor Map ('ER', block size 512)
        hybridDisc[0] = 0x45; hybridDisc[1] = 0x52
        hybridDisc[2] = 0x02; hybridDisc[3] = 0x00

        // APM Entry 1 at 512: Apple_partition_map
        func writeAPM(entryIndex: Int, totalEntries: UInt32, startBlk: UInt32, blkCnt: UInt32, name: String, type: String) {
            let off = entryIndex * 512
            hybridDisc[off] = 0x50; hybridDisc[off + 1] = 0x4D // 'PM'
            var tmp = Data()
            BinaryWriter.appendUInt32BE(totalEntries, to: &tmp)
            BinaryWriter.appendUInt32BE(startBlk, to: &tmp)
            BinaryWriter.appendUInt32BE(blkCnt, to: &tmp)
            hybridDisc.replaceSubrange((off + 4) ..< (off + 16), with: tmp)
            let nameBytes = Data(name.utf8.prefix(31))
            let typeBytes = Data(type.utf8.prefix(31))
            hybridDisc.replaceSubrange((off + 16) ..< (off + 16 + nameBytes.count), with: nameBytes)
            hybridDisc.replaceSubrange((off + 48) ..< (off + 48 + typeBytes.count), with: typeBytes)
        }
        writeAPM(entryIndex: 1, totalEntries: 2, startBlk: 1, blkCnt: 2, name: "Apple", type: "Apple_partition_map")
        writeAPM(entryIndex: 2, totalEntries: 2, startBlk: UInt32(hfsStartBlock), blkCnt: UInt32(fixture.image.count / 512), name: "GameMac", type: "Apple_HFS")

        // ISO 9660 Primary Volume Descriptor at 0x8000
        hybridDisc[0x8000] = 0x01
        hybridDisc.replaceSubrange(0x8001 ..< 0x8006, with: Data("CD001".utf8))
        hybridDisc.replaceSubrange(0x8028 ..< (0x8028 + 11), with: Data("HYBRID_GAME".utf8))

        // Place HFS volume at hfsByteOffset
        hybridDisc.replaceSubrange(hfsByteOffset ..< (hfsByteOffset + fixture.image.count), with: fixture.image)

        // Wrap logical disc inside 2352-byte Mode 1 raw CD sectors (.bin)
        let sectorCount = paddedLogicalSize / 2048
        var rawBin = Data(count: sectorCount * 2352)
        for s in 0 ..< sectorCount {
            let rawOff = s * 2352
            rawBin.replaceSubrange(rawOff ..< (rawOff + 12), with: RawCDSectorBlockSource.syncPattern)
            rawBin[rawOff + 15] = 1 // Mode 1
            let logOff = s * 2048
            rawBin.replaceSubrange((rawOff + 16) ..< (rawOff + 16 + 2048), with: hybridDisc[logOff ..< (logOff + 2048)])
        }

        let scan = try PartitionScanner.scan(source: DataBlockSource(data: rawBin, displayName: "HybridGame.bin"))
        XCTAssertNotNil(scan.rawSectorMode)
        XCTAssertTrue(scan.isHybridDisc)
        XCTAssertEqual(scan.iso9660VolumeID, "HYBRID_GAME")
        XCTAssertTrue(scan.hasApplePartitionMap)
        XCTAssertEqual(scan.hfsPartitions.count, 1)
        XCTAssertEqual(scan.hfsPartitions[0].volumeName, "Classic Test™")

        let sliced = SlicedBlockSource(
            base: scan.logicalSource,
            offset: scan.hfsPartitions[0].byteOffset,
            length: scan.hfsPartitions[0].byteLength
        )
        let vol = try HFSVolume(source: sliced)
        XCTAssertEqual(vol.mdb.volumeName, "Classic Test™")
        let games = try XCTUnwrap(vol.rootNode.children.first { $0.name == "Games" })
        let frag = try XCTUnwrap(games.children.first { $0.name == "Fragmented.dat" })
        XCTAssertEqual(try vol.readForkData(node: frag, fork: .data), fixture.fragmentedData)
    }

    // MARK: - Optional Real-World Integration Test

    /// Set `CMDE_TEST_ISO=/path/to/your-classic-mac-disc.iso` to run an integration test against a real HFS disc image.
    func testExternalHFSDiscImageIfConfigured() throws {
        guard let isoPath = ProcessInfo.processInfo.environment["CMDE_TEST_ISO"], !isoPath.isEmpty else {
            throw XCTSkip("Set CMDE_TEST_ISO=/path/to/disc.iso to run the external HFS disc integration test.")
        }
        guard FileManager.default.fileExists(atPath: isoPath) else {
            XCTFail("CMDE_TEST_ISO file not found at: \(isoPath)")
            return
        }

        let rawSource = try FileBlockSource(path: isoPath)
        let scan = try PartitionScanner.scan(source: rawSource)
        let part = try XCTUnwrap(scan.hfsPartitions.first, "Expected at least one Classic HFS partition in \(isoPath)")

        let sliced = SlicedBlockSource(base: scan.logicalSource, offset: part.byteOffset, length: part.byteLength)
        let vol = try HFSVolume(source: sliced)
        XCTAssertFalse(vol.mdb.volumeName.isEmpty)

        let stats = vol.rootNode.subtreeStats(includeHidden: true)
        XCTAssertGreaterThan(stats.files, 0)

        // Spot-check reading a real file with a resource fork from the disc if present
        let allFiles = vol.allNodesByCNID.values.filter { $0.isFile }
        if let rsrcFile = allFiles.first(where: { $0.resourceForkSize > 0 && $0.resourceForkSize < 5_000_000 }) {
            let rsrc = try vol.readForkData(node: rsrcFile, fork: .resource)
            XCTAssertEqual(rsrc.count, Int(rsrcFile.resourceForkSize))
        }
    }
}
