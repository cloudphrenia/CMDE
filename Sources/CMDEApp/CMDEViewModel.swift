import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CMDECore

public struct OpenedImageItem: Identifiable, Equatable {
    public let id: URL
    public let url: URL
    public var name: String { url.lastPathComponent }
}

public enum ActiveSource: Equatable {
    case image(URL)
    case optical(OpticalDiscInfo)

    public var displayName: String {
        switch self {
        case .image(let url): return url.lastPathComponent
        case .optical(let disc): return disc.displayTitle
        }
    }
}

public final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }

    public func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

@MainActor
public final class CMDEViewModel: ObservableObject {
    @Published public var driveManager = OpticalDriveManager()
    @Published public var openedImages: [OpenedImageItem] = []
    @Published public var activeSource: ActiveSource?

    @Published public var scanResult: DiscScanResult?
    @Published public var selectedPartition: DiscPartition?
    @Published public var volume: HFSVolume?

    @Published public var folderStack: [HFSNode] = []
    @Published public var selectedCNIDs: Set<UInt32> = []
    @Published public var inspectedNode: HFSNode?
    @Published public var searchQuery: String = ""
    @Published public var showInvisibleFiles: Bool = false
    @Published public var showInspector: Bool = true

    @Published public var isLoading: Bool = false
    @Published public var statusMessage: String?
    @Published public var errorMessage: String?
    @Published public var permissionBlockedDisc: OpticalDiscInfo?

    // Extraction & Imaging Sheet State
    @Published public var showExtractionSheet: Bool = false
    @Published public var extractionTargets: [HFSNode] = []
    @Published public var extractionOptions = ExtractionOptions()
    @Published public var isExtracting: Bool = false
    @Published public var extractionProgress: ExtractionProgress?
    @Published public var extractionSummary: ExtractionSummary?
    @Published public var extractionError: String?

    // Disc Imaging State
    @Published public var isImaging: Bool = false
    @Published public var imagingProgress: DiscImageExporter.Progress?
    @Published public var imagingTitle: String = ""

    private var activeCancellation: CancellationFlag?

    public init() {}

    public var currentFolder: HFSNode? {
        folderStack.last ?? volume?.rootNode
    }

    public var displayedItems: [(node: HFSNode, relativePath: String?)] {
        guard let volume = volume else { return [] }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return volume.rootNode.matchingNodes(query: query, includeHidden: showInvisibleFiles)
                .map { ($0.node, $0.path) }
        }
        guard let folder = currentFolder else { return [] }
        return folder.children
            .filter { showInvisibleFiles || !$0.isInvisible }
            .map { ($0, nil) }
    }

    public var selectedNodesForExtraction: [HFSNode] {
        guard let volume = volume else { return [] }
        return selectedCNIDs.compactMap { volume.allNodesByCNID[$0] }
    }

    // MARK: - Open File / Optical Disc

    public func presentOpenImagePanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Classic Mac Disc Image"
        panel.message = "Select an ISO, CDR, Toast, DSK, HFV, IMG, DMG, or BIN disc image."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let exts = ["iso", "cdr", "toast", "img", "dsk", "hfv", "bin", "dmg", "hfs"]
        panel.allowedContentTypes = exts.compactMap { UTType(filenameExtension: $0) } + [.diskImage, .data]
        if panel.runModal() == .OK, let url = panel.url {
            openImageFile(url: url)
        }
    }

    public func openImageFile(url: URL) {
        let standardized = url.standardizedFileURL
        if !openedImages.contains(where: { $0.url == standardized }) {
            openedImages.insert(OpenedImageItem(id: standardized, url: standardized), at: 0)
        }
        activeSource = .image(standardized)
        permissionBlockedDisc = nil
        loadSource(path: standardized.path, knownSize: nil, blockSize: nil)
    }

    public func openOpticalDisc(_ disc: OpticalDiscInfo) {
        activeSource = .optical(disc)
        permissionBlockedDisc = nil
        errorMessage = nil
        isLoading = true
        statusMessage = disc.isMounted ? "Unmounting \(disc.mountedVolumeKind ?? "volume") on \(disc.bsdName)…" : "Scanning \(disc.bsdName)…"

        Task {
            do {
                if disc.isMounted {
                    try await driveManager.unmountWholeDisc(bsdName: disc.bsdName)
                }
                loadSource(
                    path: disc.rawDevicePath,
                    knownSize: disc.mediaSize > 0 ? disc.mediaSize : nil,
                    blockSize: max(disc.blockSize, 512),
                    opticalFallback: disc
                )
            } catch {
                self.isLoading = false
                self.statusMessage = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func ejectOpticalDisc(_ disc: OpticalDiscInfo) {
        Task {
            do {
                if activeSource == .optical(disc) {
                    clearLoadedVolume()
                    activeSource = nil
                }
                try await driveManager.ejectDisc(bsdName: disc.bsdName)
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func imageBlockedDiscWithAdmin(_ disc: OpticalDiscInfo) {
        let savePanel = NSSavePanel()
        savePanel.title = "Save Disc Image (Admin)"
        savePanel.message = "CMDE will read the raw optical disc using administrator authorization and save a local image you can browse and extract."
        let baseName = MacRoman.sanitizeFilenameForPOSIX(disc.volumeName ?? disc.bsdName, preserveFinderSlashAsColon: false)
        savePanel.nameFieldStringValue = "\(baseName).iso"
        savePanel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]

        guard savePanel.runModal() == .OK, let destURL = savePanel.url else { return }

        isLoading = true
        statusMessage = "Imaging \(disc.rawDevicePath) to \(destURL.lastPathComponent)…"
        errorMessage = nil
        permissionBlockedDisc = nil

        Task {
            do {
                if disc.isMounted {
                    try? await driveManager.unmountWholeDisc(bsdName: disc.bsdName)
                }
                try await OpticalDriveManager.imageDiscWithAdminPrompt(rawDevicePath: disc.rawDevicePath, destinationURL: destURL)
                self.isLoading = false
                self.statusMessage = nil
                self.openImageFile(url: destURL)
            } catch CMDEError.cancelled {
                self.isLoading = false
                self.statusMessage = nil
            } catch {
                self.isLoading = false
                self.statusMessage = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func loadSource(path: String, knownSize: UInt64?, blockSize: UInt64?, opticalFallback: OpticalDiscInfo? = nil) {
        isLoading = true
        errorMessage = nil
        statusMessage = "Scanning disc layout and HFS catalog…"

        Task.detached(priority: .userInitiated) {
            do {
                let rawSource = try FileBlockSource(path: path, knownSize: knownSize, sectorAlignment: blockSize)
                let scan = try PartitionScanner.scan(source: rawSource)

                guard let firstHFS = scan.hfsPartitions.first else {
                    await MainActor.run {
                        self.scanResult = scan
                        self.selectedPartition = nil
                        self.volume = nil
                        self.folderStack = []
                        self.selectedCNIDs = []
                        self.inspectedNode = nil
                        self.isLoading = false
                        self.statusMessage = nil
                        if scan.partitions.contains(where: { $0.format == .hfsPlus || $0.format == .hfsPlusWrapped }) {
                            self.errorMessage = "This disc contains an HFS+ (Mac OS Extended) volume rather than Classic HFS. Modern macOS can open HFS+ discs natively in Finder."
                        } else if scan.hasISO9660 {
                            self.errorMessage = "Only an ISO 9660 filesystem was found (no Classic HFS partition)."
                        } else {
                            self.errorMessage = CMDEError.noHFSVolumeFound.localizedDescription
                        }
                    }
                    return
                }

                let sliced = SlicedBlockSource(
                    base: scan.logicalSource,
                    offset: firstHFS.byteOffset,
                    length: firstHFS.byteLength,
                    displayName: firstHFS.volumeName
                )
                let parsedVol = try HFSVolume(source: sliced)

                await MainActor.run {
                    self.scanResult = scan
                    self.selectedPartition = firstHFS
                    self.volume = parsedVol
                    self.folderStack = [parsedVol.rootNode]
                    self.selectedCNIDs = []
                    self.inspectedNode = parsedVol.rootNode.children.first ?? parsedVol.rootNode
                    self.searchQuery = ""
                    self.isLoading = false
                    self.statusMessage = nil
                    self.errorMessage = nil
                }
            } catch let err as CMDEError {
                await MainActor.run {
                    self.clearLoadedVolume()
                    self.isLoading = false
                    self.statusMessage = nil
                    if case .permissionDenied = err, let disc = opticalFallback {
                        self.permissionBlockedDisc = disc
                    }
                    self.errorMessage = err.localizedDescription
                }
            } catch {
                await MainActor.run {
                    self.clearLoadedVolume()
                    self.isLoading = false
                    self.statusMessage = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func selectPartition(_ partition: DiscPartition) {
        guard let scan = scanResult, partition.isReadableHFS else { return }
        isLoading = true
        errorMessage = nil
        statusMessage = "Loading volume '\(partition.volumeName)'…"

        Task.detached(priority: .userInitiated) {
            do {
                let sliced = SlicedBlockSource(
                    base: scan.logicalSource,
                    offset: partition.byteOffset,
                    length: partition.byteLength,
                    displayName: partition.volumeName
                )
                let parsedVol = try HFSVolume(source: sliced)
                await MainActor.run {
                    self.selectedPartition = partition
                    self.volume = parsedVol
                    self.folderStack = [parsedVol.rootNode]
                    self.selectedCNIDs = []
                    self.inspectedNode = parsedVol.rootNode.children.first ?? parsedVol.rootNode
                    self.searchQuery = ""
                    self.isLoading = false
                    self.statusMessage = nil
                }
            } catch {
                await MainActor.run {
                    self.isLoading = false
                    self.statusMessage = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    public func clearLoadedVolume() {
        scanResult = nil
        selectedPartition = nil
        volume = nil
        folderStack = []
        selectedCNIDs = []
        inspectedNode = nil
        searchQuery = ""
    }

    // MARK: - Navigation & Selection

    public func navigateInto(_ folder: HFSNode) {
        guard folder.isFolder else { return }
        searchQuery = ""
        if let idx = folderStack.firstIndex(where: { $0.cnid == folder.cnid }) {
            folderStack = Array(folderStack.prefix(idx + 1))
        } else {
            folderStack.append(folder)
        }
        inspectedNode = folder.children.first ?? folder
    }

    public func navigateBack() {
        guard folderStack.count > 1 else { return }
        folderStack.removeLast()
        inspectedNode = currentFolder?.children.first ?? currentFolder
    }

    public func navigateToBreadcrumb(index: Int) {
        guard index >= 0, index < folderStack.count else { return }
        folderStack = Array(folderStack.prefix(index + 1))
        searchQuery = ""
    }

    public func toggleSelection(for node: HFSNode) {
        if selectedCNIDs.contains(node.cnid) {
            selectedCNIDs.remove(node.cnid)
        } else {
            selectedCNIDs.insert(node.cnid)
        }
    }

    public func selectAllVisible() {
        for item in displayedItems {
            selectedCNIDs.insert(item.node.cnid)
        }
    }

    public func clearSelection() {
        selectedCNIDs.removeAll()
    }

    // MARK: - Extraction

    public func beginExtractAll() {
        guard let volume = volume else { return }
        extractionTargets = [volume.rootNode]
        extractionOptions.createRootVolumeFolder = true
        extractionSummary = nil
        extractionProgress = nil
        extractionError = nil
        showExtractionSheet = true
    }

    public func beginExtractSelected() {
        let targets = selectedNodesForExtraction
        if targets.isEmpty {
            beginExtractAll()
            return
        }
        extractionTargets = targets
        extractionOptions.createRootVolumeFolder = false
        extractionSummary = nil
        extractionProgress = nil
        extractionError = nil
        showExtractionSheet = true
    }

    public func beginExtractNode(_ node: HFSNode) {
        extractionTargets = [node]
        extractionOptions.createRootVolumeFolder = (node.cnid == HFSVolume.rootFolderCNID)
        extractionSummary = nil
        extractionProgress = nil
        extractionError = nil
        showExtractionSheet = true
    }

    public func chooseDestinationAndExtract() {
        guard let volume = volume else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose Extraction Destination Folder"
        panel.prompt = "Extract Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        let targets = extractionTargets
        let options = extractionOptions
        let cancelFlag = CancellationFlag()
        self.activeCancellation = cancelFlag
        self.isExtracting = true
        self.extractionError = nil
        self.extractionSummary = nil
        self.extractionProgress = ExtractionProgress(filesCompleted: 0, totalFiles: 0, bytesWritten: 0, totalBytes: 0, currentItem: "Preparing…")

        Task.detached(priority: .userInitiated) {
            let extractor = HFSExtractor(volume: volume)
            do {
                let summary = try extractor.extract(
                    nodes: targets,
                    to: destURL,
                    options: options,
                    isCancelled: { cancelFlag.isCancelled },
                    onProgress: { prog in
                        Task { @MainActor in
                            self.extractionProgress = prog
                        }
                    }
                )
                await MainActor.run {
                    self.isExtracting = false
                    self.activeCancellation = nil
                    self.extractionSummary = summary
                }
            } catch CMDEError.cancelled {
                await MainActor.run {
                    self.isExtracting = false
                    self.activeCancellation = nil
                    self.extractionError = "Extraction was cancelled."
                }
            } catch {
                await MainActor.run {
                    self.isExtracting = false
                    self.activeCancellation = nil
                    self.extractionError = error.localizedDescription
                }
            }
        }
    }

    public func cancelActiveOperation() {
        activeCancellation?.cancel()
    }

    // MARK: - Save HFS Partition / Full Disc Image (for Emulators)

    public func exportHFSPartitionImage() {
        guard let volume = volume else { return }
        let panel = NSSavePanel()
        panel.title = "Save Classic HFS Volume Image"
        panel.message = "Exports a clean .dsk HFS volume image compatible with SheepShaver, Basilisk II, Mini vMac, and QEMU."
        let baseName = MacRoman.sanitizeFilenameForPOSIX(volume.mdb.volumeName, preserveFinderSlashAsColon: false)
        panel.nameFieldStringValue = "\(baseName).dsk"
        panel.allowedContentTypes = [UTType(filenameExtension: "dsk") ?? .data]

        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        runImageExport(source: volume.source, to: destURL, title: "Saving HFS Volume Image (\(destURL.lastPathComponent))…")
    }

    public func exportFullDiscImage() {
        guard let scan = scanResult else { return }
        let panel = NSSavePanel()
        panel.title = "Save Full Logical Disc Image"
        panel.message = "Saves the entire disc (including hybrid ISO 9660 + HFS partitions) as a standard .iso image."
        let baseName = MacRoman.sanitizeFilenameForPOSIX(volume?.mdb.volumeName ?? scan.sourceName, preserveFinderSlashAsColon: false)
        panel.nameFieldStringValue = "\(baseName).iso"
        panel.allowedContentTypes = [UTType(filenameExtension: "iso") ?? .data]

        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        runImageExport(source: scan.logicalSource, to: destURL, title: "Saving Full Disc Image (\(destURL.lastPathComponent))…")
    }

    private func runImageExport(source: BlockSource, to destURL: URL, title: String) {
        let cancelFlag = CancellationFlag()
        self.activeCancellation = cancelFlag
        self.isImaging = true
        self.imagingTitle = title
        self.imagingProgress = DiscImageExporter.Progress(bytesCopied: 0, totalBytes: source.totalSize)
        self.errorMessage = nil

        Task.detached(priority: .userInitiated) {
            do {
                try DiscImageExporter.export(
                    source: source,
                    to: destURL,
                    isCancelled: { cancelFlag.isCancelled },
                    onProgress: { prog in
                        Task { @MainActor in
                            self.imagingProgress = prog
                        }
                    }
                )
                await MainActor.run {
                    self.isImaging = false
                    self.activeCancellation = nil
                    NSWorkspace.shared.activateFileViewerSelecting([destURL])
                }
            } catch CMDEError.cancelled {
                await MainActor.run {
                    self.isImaging = false
                    self.activeCancellation = nil
                }
            } catch {
                await MainActor.run {
                    self.isImaging = false
                    self.activeCancellation = nil
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
