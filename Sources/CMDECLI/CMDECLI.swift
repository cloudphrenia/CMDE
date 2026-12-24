import Foundation
import CMDECore

@main
struct CMDECLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            exit(0)
        }

        do {
            switch command {
            case "inspect":
                guard args.count >= 2 else { throw CLIError("Missing path argument.") }
                try runInspect(path: args[1])
            case "list":
                guard args.count >= 2 else { throw CLIError("Missing path argument.") }
                let includeHidden = args.contains("--hidden")
                try runList(path: args[1], includeHidden: includeHidden)
            case "extract":
                try runExtract(args: Array(args.dropFirst()))
            case "image":
                try runImage(args: Array(args.dropFirst()))
            case "drives":
                runDrives()
            case "-h", "--help", "help":
                printUsage()
            default:
                throw CLIError("Unknown command '\(command)'. Run 'cmde-cli help'.")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private struct CLIError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func printUsage() {
        print("""
        Classic Mac Disc Extractor CLI (cmde-cli)

        Usage:
          cmde-cli drives
          cmde-cli inspect <image-or-device>
          cmde-cli list <image-or-device> [--hidden]
          cmde-cli extract <image-or-device> -o <dest-dir> [--format native|macbinary|appledouble|data] [--hidden] [--system] [--no-root-folder]
          cmde-cli image <image-or-device> -o <dest.dsk>
        """)
    }

    private static func runDrives() {
        let discs = OpticalDriveManager.discoverOpticalDiscs()
        if discs.isEmpty {
            print("No optical discs detected.")
            return
        }
        for d in discs {
            print("\(d.bsdName) (\(d.rawDevicePath)) - \(d.deviceModel) [\(d.mediaType)] mounted=\(d.isMounted) kind=\(d.mountedVolumeKind ?? "none") name=\(d.volumeName ?? "")")
        }
    }

    private static func openFirstHFS(path: String) throws -> (DiscScanResult, DiscPartition, HFSVolume) {
        let raw = try FileBlockSource(path: path)
        let scan = try PartitionScanner.scan(source: raw)
        guard let part = scan.hfsPartitions.first else {
            throw CMDEError.noHFSVolumeFound
        }
        let sliced = SlicedBlockSource(base: scan.logicalSource, offset: part.byteOffset, length: part.byteLength, displayName: part.volumeName)
        let vol = try HFSVolume(source: sliced)
        return (scan, part, vol)
    }

    private static func runInspect(path: String) throws {
        let raw = try FileBlockSource(path: path)
        let scan = try PartitionScanner.scan(source: raw)
        print("Source: \(scan.sourceName)")
        print("Format: \(scan.formatSummary)")
        if let rawMode = scan.rawSectorMode {
            print("Raw CD Mode: \(rawMode)")
        }
        if scan.hasISO9660 {
            print("ISO 9660 Volume ID: \(scan.iso9660VolumeID ?? "(unnamed)")")
        }
        print("Partitions (\(scan.partitions.count)):")
        for p in scan.partitions {
            print("  [\(p.partitionIndex)] \(p.volumeName) (\(p.partitionType)) - \(p.format.rawValue) @ offset \(p.byteOffset), length \(p.byteLength)")
        }
        if let first = scan.hfsPartitions.first {
            let sliced = SlicedBlockSource(base: scan.logicalSource, offset: first.byteOffset, length: first.byteLength, displayName: first.volumeName)
            let vol = try HFSVolume(source: sliced)
            let stats = vol.rootNode.subtreeStats(includeHidden: true)
            print("HFS Volume: \(vol.mdb.volumeName)")
            print("  Allocation blocks: \(vol.mdb.allocationBlockCount) x \(vol.mdb.allocationBlockSize) bytes")
            print("  Files: \(stats.files), Folders: \(stats.folders)")
            print("  Data fork total: \(stats.dataBytes) bytes, Resource fork total: \(stats.resourceBytes) bytes")
            if !vol.orphanedNodes.isEmpty {
                print("  Orphaned nodes: \(vol.orphanedNodes.count)")
            }
        }
    }

    private static func runList(path: String, includeHidden: Bool) throws {
        let (_, _, vol) = try openFirstHFS(path: path)
        func walk(_ node: HFSNode, prefix: String) {
            for child in node.children {
                if !includeHidden && child.isInvisible { continue }
                let fullPath = prefix.isEmpty ? child.name : "\(prefix)/\(child.name)"
                if child.isFolder {
                    print("[DIR ] \(fullPath)/")
                    walk(child, prefix: fullPath)
                } else {
                    let tc = "\(child.fileType.isEmpty ? "----" : child.fileType)/\(child.fileCreator.isEmpty ? "----" : child.fileCreator)"
                    print("[FILE] \(tc)  data=\(child.dataForkSize)  rsrc=\(child.resourceForkSize)  \(fullPath)")
                }
            }
        }
        walk(vol.rootNode, prefix: "")
    }

    private static func runExtract(args: [String]) throws {
        guard let sourcePath = args.first else { throw CLIError("Missing source path.") }
        var destPath: String?
        var options = ExtractionOptions()

        var i = 1
        while i < args.count {
            switch args[i] {
            case "-o", "--output":
                i += 1
                guard i < args.count else { throw CLIError("Missing value for -o") }
                destPath = args[i]
            case "--format":
                i += 1
                guard i < args.count, let fmt = ExtractionFormat(rawValue: args[i].lowercased()) else {
                    throw CLIError("Invalid --format (use native, macbinary, appledouble, or data)")
                }
                options.format = fmt
            case "--hidden":
                options.includeInvisibleFiles = true
            case "--system":
                options.includeClassicSystemFiles = true
            case "--no-root-folder":
                options.createRootVolumeFolder = false
            default:
                throw CLIError("Unknown option '\(args[i])'")
            }
            i += 1
        }

        guard let dest = destPath else { throw CLIError("Missing -o <dest-dir>") }
        let (_, _, vol) = try openFirstHFS(path: sourcePath)
        let extractor = HFSExtractor(volume: vol)
        let summary = try extractor.extract(nodes: [vol.rootNode], to: URL(fileURLWithPath: dest), options: options)
        print("Extracted \(summary.filesExtracted) files, \(summary.foldersCreated) folders -> \(summary.destinationURL.path)")
        print("Data bytes: \(summary.dataBytesExtracted), Resource bytes: \(summary.resourceBytesExtracted)")
        if !summary.warnings.isEmpty {
            print("Warnings (\(summary.warnings.count)):")
            for w in summary.warnings { print("  - \(w)") }
        }
    }

    private static func runImage(args: [String]) throws {
        guard let sourcePath = args.first else { throw CLIError("Missing source path.") }
        var destPath: String?
        var i = 1
        while i < args.count {
            if args[i] == "-o" || args[i] == "--output" {
                i += 1
                guard i < args.count else { throw CLIError("Missing value for -o") }
                destPath = args[i]
            }
            i += 1
        }
        guard let dest = destPath else { throw CLIError("Missing -o <dest.dsk>") }
        let (_, _, vol) = try openFirstHFS(path: sourcePath)
        try DiscImageExporter.export(source: vol.source, to: URL(fileURLWithPath: dest))
        print("Saved HFS volume image (\(vol.source.totalSize) bytes) to \(dest)")
    }
}
