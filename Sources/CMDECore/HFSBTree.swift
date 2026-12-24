import Foundation

/// Parsed Header Record of an HFS B-Tree (Record 0 of Node 0).
public struct HFSBTreeHeader: Sendable {
    public let treeDepth: UInt16
    public let rootNode: UInt32
    public let leafRecordCount: UInt32
    public let firstLeafNode: UInt32
    public let lastLeafNode: UInt32
    public let nodeSize: UInt16
    public let maxKeyLength: UInt16
    public let totalNodes: UInt32
    public let freeNodes: UInt32

    public static func parse(from nodeData: Data) throws -> HFSBTreeHeader {
        guard nodeData.count >= 512 else {
            throw CMDEError.invalidBTree("Header node too short (\(nodeData.count) bytes)")
        }
        let ndType = nodeData[8]
        guard ndType == 0x01 else {
            throw CMDEError.invalidBTree(String(format: "Expected header node type 0x01, got 0x%02X", ndType))
        }
        // Header record starts immediately after the 14-byte node descriptor (offset 14)
        let off = 14
        guard let depth = BinaryReader.readUInt16BE(nodeData, at: off + 0),
              let root = BinaryReader.readUInt32BE(nodeData, at: off + 2),
              let nRecs = BinaryReader.readUInt32BE(nodeData, at: off + 6),
              let fNode = BinaryReader.readUInt32BE(nodeData, at: off + 10),
              let lNode = BinaryReader.readUInt32BE(nodeData, at: off + 14),
              let nodeSize = BinaryReader.readUInt16BE(nodeData, at: off + 18),
              let keyLen = BinaryReader.readUInt16BE(nodeData, at: off + 20),
              let nNodes = BinaryReader.readUInt32BE(nodeData, at: off + 22),
              let freeNodes = BinaryReader.readUInt32BE(nodeData, at: off + 26) else {
            throw CMDEError.invalidBTree("Truncated B-tree header record")
        }
        guard nodeSize == 512 else {
            throw CMDEError.invalidBTree("Unsupported classic HFS B-tree node size \(nodeSize)")
        }
        return HFSBTreeHeader(
            treeDepth: depth,
            rootNode: root,
            leafRecordCount: nRecs,
            firstLeafNode: fNode,
            lastLeafNode: lNode,
            nodeSize: nodeSize,
            maxKeyLength: keyLen,
            totalNodes: nNodes,
            freeNodes: freeNodes
        )
    }
}

/// Parsed single 512-byte HFS B-Tree node with its extracted record slices.
public struct HFSBTreeNode: Sendable {
    public static let typeIndex: UInt8 = 0x00
    public static let typeHeader: UInt8 = 0x01
    public static let typeMap: UInt8 = 0x02
    public static let typeLeaf: UInt8 = 0xFF

    public let nodeNumber: UInt32
    public let forwardLink: UInt32
    public let backwardLink: UInt32
    public let type: UInt8
    public let height: UInt8
    public let records: [Data]

    public static func parse(nodeNumber: UInt32, data: Data) throws -> HFSBTreeNode {
        let nodeSize = data.count
        guard nodeSize >= 512 else {
            throw CMDEError.invalidBTree("Node \(nodeNumber) truncated (\(nodeSize) bytes)")
        }
        guard let fLink = BinaryReader.readUInt32BE(data, at: 0),
              let bLink = BinaryReader.readUInt32BE(data, at: 4),
              let ndType = BinaryReader.readUInt8(data, at: 8),
              let height = BinaryReader.readUInt8(data, at: 9),
              let nRecs = BinaryReader.readUInt16BE(data, at: 10) else {
            throw CMDEError.invalidBTree("Node \(nodeNumber) descriptor unreadable")
        }

        var records: [Data] = []
        records.reserveCapacity(Int(nRecs))

        let maxPossibleOffsets = (nodeSize - 14) / 2
        guard Int(nRecs) + 1 <= maxPossibleOffsets else {
            throw CMDEError.invalidBTree("Node \(nodeNumber) reports invalid record count \(nRecs)")
        }

        for i in 0 ..< Int(nRecs) {
            guard let startOff = BinaryReader.readUInt16BE(data, at: nodeSize - 2 * (i + 1)),
                  let endOff = BinaryReader.readUInt16BE(data, at: nodeSize - 2 * (i + 2)) else {
                throw CMDEError.invalidBTree("Node \(nodeNumber) record \(i) offset table unreadable")
            }
            let s = Int(startOff)
            let e = Int(endOff)
            guard s >= 14, e >= s, e <= nodeSize - 2 * (Int(nRecs) + 1) else {
                // Gracefully stop if trailing offset is out of range on slightly quirky mastered CDs
                continue
            }
            if let slice = BinaryReader.readSlice(data, at: s, count: e - s) {
                records.append(slice)
            }
        }

        return HFSBTreeNode(
            nodeNumber: nodeNumber,
            forwardLink: fLink,
            backwardLink: bLink,
            type: ndType,
            height: height,
            records: records
        )
    }
}

/// Reads an HFS B-Tree file (Catalog or Extents Overflow) from a volume using its extent list.
public struct HFSBTreeReader: Sendable {
    public let header: HFSBTreeHeader
    private let readNodeBlock: @Sendable (UInt32) throws -> Data

    public init(readNode: @escaping @Sendable (UInt32) throws -> Data) throws {
        self.readNodeBlock = readNode
        let node0 = try readNode(0)
        self.header = try HFSBTreeHeader.parse(from: node0)
    }

    public func readNode(_ nodeNumber: UInt32) throws -> HFSBTreeNode {
        let data = try readNodeBlock(nodeNumber)
        return try HFSBTreeNode.parse(nodeNumber: nodeNumber, data: data)
    }

    /// Iterates every leaf record in forward linked-list order starting from `header.firstLeafNode`,
    /// with visited-node cycle detection.
    public func enumerateLeafRecords(_ body: (Data) throws -> Void) throws {
        guard header.firstLeafNode != 0 else { return }

        var visited = Set<UInt32>()
        var current = header.firstLeafNode

        while current != 0 {
            if visited.contains(current) {
                throw CMDEError.invalidBTree("Cycle detected in B-tree leaf chain at node \(current)")
            }
            if current >= header.totalNodes && header.totalNodes > 0 {
                throw CMDEError.invalidBTree("Leaf node \(current) out of bounds (totalNodes=\(header.totalNodes))")
            }
            visited.insert(current)

            let node = try readNode(current)
            if node.type == HFSBTreeNode.typeLeaf {
                for rec in node.records {
                    try body(rec)
                }
            }
            current = node.forwardLink
        }
    }
}
