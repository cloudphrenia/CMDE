import SwiftUI
import CMDECore

struct ContentBrowserView: View {
    @ObservedObject var vm: CMDEViewModel

    var body: some View {
        ZStack {
            if vm.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text(vm.statusMessage ?? "Reading Classic Mac disc…")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let volume = vm.volume {
                HSplitView {
                    VStack(spacing: 0) {
                        VolumeHeaderBar(vm: vm, volume: volume)
                        Divider()
                        BreadcrumbAndFilterBar(vm: vm)
                        Divider()
                        FileListTable(vm: vm)
                    }
                    .frame(minWidth: 460)

                    if vm.showInspector {
                        InspectorPanel(vm: vm, volume: volume)
                            .frame(minWidth: 240, idealWidth: 270, maxWidth: 340)
                    }
                }
            } else {
                EmptyWelcomeView(vm: vm)
            }
        }
        .overlay(alignment: .bottom) {
            if vm.isImaging, let prog = vm.imagingProgress {
                ImagingBanner(title: vm.imagingTitle, progress: prog) {
                    vm.cancelActiveOperation()
                }
                .padding(16)
            }
        }
    }
}

// MARK: - Welcome / Error Empty State

private struct EmptyWelcomeView: View {
    @ObservedObject var vm: CMDEViewModel

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 64, weight: .thin))
                .foregroundStyle(Color.accentColor)

            VStack(spacing: 6) {
                Text("Classic Mac Disc Extractor")
                    .font(.title.weight(.semibold))
                Text("Browse and extract files, resource forks, and Finder metadata from Classic Mac HFS & Hybrid ISO 9660 + HFS discs.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            if let error = vm.errorMessage {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let blockedDisc = vm.permissionBlockedDisc {
                        Button("Image Disc with Admin Authorization…") {
                            vm.imageBlockedDiscWithAdmin(blockedDisc)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(14)
                .frame(maxWidth: 480)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.35), lineWidth: 1))
            }

            HStack(spacing: 12) {
                Button {
                    vm.presentOpenImagePanel()
                } label: {
                    Label("Open Disc Image…", systemImage: "folder.badge.plus")
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if let firstDisc = vm.driveManager.discs.first {
                    Button {
                        vm.openOpticalDisc(firstDisc)
                    } label: {
                        Label("Scan \(firstDisc.displayTitle)", systemImage: "opticaldiscdrive.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }

            VStack(spacing: 4) {
                Text("Drag & drop a disc image anywhere into this window")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Supported: Physical CD/DVD Drives · .iso · .cdr · .toast · .dsk · .hfv · .img · .bin (2352-byte raw CD)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Volume Header Bar

private struct VolumeHeaderBar: View {
    @ObservedObject var vm: CMDEViewModel
    let volume: HFSVolume

    var body: some View {
        let stats = volume.rootNode.subtreeStats(includeHidden: true)
        HStack(spacing: 12) {
            Image(systemName: "opticaldisc.fill")
                .font(.system(size: 28))
                .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(volume.mdb.volumeName)
                        .font(.title3.weight(.semibold))
                    if let scan = vm.scanResult {
                        Text(scan.isHybridDisc ? "Hybrid ISO + HFS" : "Classic HFS")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(scan.isHybridDisc ? Color.orange.opacity(0.18) : Color.blue.opacity(0.16)))
                            .foregroundStyle(scan.isHybridDisc ? .orange : .blue)
                    }
                }
                Text("\(stats.files) files · \(stats.folders) folders · Data \(formatBytes(stats.dataBytes)) · Resources \(formatBytes(stats.resourceBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                if !vm.selectedCNIDs.isEmpty {
                    Button {
                        vm.beginExtractSelected()
                    } label: {
                        Label("Extract Selected (\(vm.selectedCNIDs.count))…", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        vm.beginExtractAll()
                    } label: {
                        Label("Extract All…", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }

                Menu {
                    Button("Extract Entire Volume…") {
                        vm.beginExtractAll()
                    }
                    Divider()
                    Button("Save Classic HFS Volume Image (.dsk)…") {
                        vm.exportHFSPartitionImage()
                    }
                    Button("Save Full Disc Image (.iso)…") {
                        vm.exportFullDiscImage()
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.down")
                }
                .menuStyle(.borderedButton)
                .fixedSize()

                Button {
                    vm.showInspector.toggle()
                } label: {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(.bordered)
                .help("Toggle File Inspector (⌘I)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - Breadcrumb & Filter Bar

private struct BreadcrumbAndFilterBar: View {
    @ObservedObject var vm: CMDEViewModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                vm.navigateBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .disabled(vm.folderStack.count <= 1)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(vm.folderStack.enumerated()), id: \.element.cnid) { index, folder in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            vm.navigateToBreadcrumb(index: index)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: index == 0 ? "opticaldisc" : "folder.fill")
                                    .font(.caption)
                                    .foregroundStyle(index == vm.folderStack.count - 1 ? Color.accentColor : .secondary)
                                Text(folder.name)
                                    .font(.callout.weight(index == vm.folderStack.count - 1 ? .semibold : .regular))
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(index == vm.folderStack.count - 1 ? Color.accentColor.opacity(0.12) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Filter name or Type/Creator…", text: $vm.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(width: 175)
                if !vm.searchQuery.isEmpty {
                    Button {
                        vm.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor.controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))

            Toggle("Hidden", isOn: $vm.showInvisibleFiles)
                .toggleStyle(.checkbox)
                .font(.caption)
                .help("Show Classic Mac invisible files (Desktop DB, Desktop DF, Icon, etc.)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.45))
    }
}

// MARK: - File List Table

private struct FileListTable: View {
    @ObservedObject var vm: CMDEViewModel

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()

    var body: some View {
        let items = vm.displayedItems

        VStack(spacing: 0) {
            // Column Headers
            HStack(spacing: 8) {
                Button {
                    if vm.selectedCNIDs.isEmpty {
                        vm.selectAllVisible()
                    } else {
                        vm.clearSelection()
                    }
                } label: {
                    Image(systemName: vm.selectedCNIDs.isEmpty ? "square" : "checkmark.square.fill")
                        .foregroundStyle(vm.selectedCNIDs.isEmpty ? .secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .frame(width: 20)
                .help(vm.selectedCNIDs.isEmpty ? "Select all visible items" : "Clear selection")

                Text("Name")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Type / Creator")
                    .frame(width: 105, alignment: .leading)
                Text("Data Fork")
                    .frame(width: 78, alignment: .trailing)
                Text("Resource Fork")
                    .frame(width: 92, alignment: .trailing)
                Text("Modified")
                    .frame(width: 140, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: vm.searchQuery.isEmpty ? "folder" : "magnifyingglass")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text(vm.searchQuery.isEmpty ? "This folder is empty" : "No matching files found")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items, id: \.node.cnid) { item in
                            FileRowView(
                                node: item.node,
                                relativePath: item.relativePath,
                                isChecked: vm.selectedCNIDs.contains(item.node.cnid),
                                isInspected: vm.inspectedNode?.cnid == item.node.cnid,
                                dateFormatter: Self.dateFormatter,
                                onToggleCheck: { vm.toggleSelection(for: item.node) },
                                onSelect: { vm.inspectedNode = item.node },
                                onOpenFolder: {
                                    if item.node.isFolder {
                                        vm.navigateInto(item.node)
                                    }
                                },
                                onExtractSingle: { vm.beginExtractNode(item.node) }
                            )
                            Divider().opacity(0.35)
                        }
                    }
                }
            }
        }
    }
}

private struct FileRowView: View {
    let node: HFSNode
    let relativePath: String?
    let isChecked: Bool
    let isInspected: Bool
    let dateFormatter: DateFormatter
    let onToggleCheck: () -> Void
    let onSelect: () -> Void
    let onOpenFolder: () -> Void
    let onExtractSingle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleCheck) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isChecked ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 20)

            HStack(spacing: 7) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(node.name)
                            .font(.callout)
                            .opacity(node.isInvisible ? 0.55 : 1.0)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if node.isInvisible {
                            Text("Hidden")
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.secondary.opacity(0.2)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let path = relativePath {
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Type / Creator badge
            Group {
                if node.isFolder {
                    Text("\(node.children.count) items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if !node.fileType.isEmpty || !node.fileCreator.isEmpty {
                    Text("\(node.fileType.isEmpty ? "----" : node.fileType) · \(node.fileCreator.isEmpty ? "----" : node.fileCreator)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    Text("—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 105, alignment: .leading)

            // Data Fork Size
            Text(node.isFolder ? "—" : formatBytes(UInt64(node.dataForkSize)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(node.dataForkSize > 0 ? .primary : .secondary)
                .frame(width: 78, alignment: .trailing)

            // Resource Fork Size
            Group {
                if node.isFile && node.resourceForkSize > 0 {
                    Text(formatBytes(UInt64(node.resourceForkSize)))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.purple.opacity(0.16)))
                        .foregroundStyle(.purple)
                } else {
                    Text("—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 92, alignment: .trailing)

            // Modified Date
            Text(node.modificationDate.map { dateFormatter.string(from: $0) } ?? "—")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 140, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(isInspected ? Color.accentColor.opacity(0.12) : Color.clear)
        .onTapGesture(count: 2) {
            onSelect()
            onOpenFolder()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .contextMenu {
            if node.isFolder {
                Button("Open Folder") { onOpenFolder() }
            }
            Button("Extract '\(node.name)'…") { onExtractSingle() }
            Button(isChecked ? "Deselect" : "Select for Extraction") { onToggleCheck() }
        }
    }

    private var iconName: String {
        if node.isFolder { return "folder.fill" }
        if node.isApplication { return "app.fill" }
        if node.isAlias { return "arrowshape.turn.up.right.fill" }
        if node.resourceForkSize > 0 && node.dataForkSize == 0 { return "doc.badge.gearshape" }
        return "doc.fill"
    }

    private var iconColor: Color {
        if node.isFolder { return .blue }
        if node.isApplication { return .purple }
        if node.isAlias { return .orange }
        return .secondary
    }
}

// MARK: - Inspector Panel

private struct InspectorPanel: View {
    @ObservedObject var vm: CMDEViewModel
    let volume: HFSVolume

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .medium
        return df
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let node = vm.inspectedNode {
                    HStack(spacing: 10) {
                        Image(systemName: node.isFolder ? "folder.fill" : (node.isApplication ? "app.fill" : "doc.fill"))
                            .font(.title2)
                            .foregroundStyle(node.isFolder ? .blue : (node.isApplication ? .purple : .secondary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.name)
                                .font(.headline)
                                .lineLimit(2)
                            Text(node.isFolder ? "Classic HFS Folder" : (node.isApplication ? "Classic Mac Application" : "Classic HFS File"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        vm.beginExtractNode(node)
                    } label: {
                        Label("Extract This Item…", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Divider()

                    InspectorSection(title: "Catalog Info") {
                        InspectorRow(label: "CNID", value: "\(node.cnid)")
                        InspectorRow(label: "Parent CNID", value: "\(node.parentCNID)")
                        if node.isFile {
                            InspectorRow(label: "File Type", value: node.fileType.isEmpty ? "None" : node.fileType, monospaced: true)
                            InspectorRow(label: "Creator Code", value: node.fileCreator.isEmpty ? "None" : node.fileCreator, monospaced: true)
                        }
                        InspectorRow(label: "Created", value: node.creationDate.map { Self.dateFormatter.string(from: $0) } ?? "—")
                        InspectorRow(label: "Modified", value: node.modificationDate.map { Self.dateFormatter.string(from: $0) } ?? "—")
                    }

                    if node.isFile {
                        let dataExtents = volume.fullExtents(for: node, fork: .data)
                        let rsrcExtents = volume.fullExtents(for: node, fork: .resource)
                        InspectorSection(title: "Forks & Extents") {
                            InspectorRow(label: "Data Fork", value: "\(formatBytes(UInt64(node.dataForkSize))) (\(node.dataForkSize) B)")
                            InspectorRow(label: "Data Extents", value: "\(dataExtents.count) extent(s)")
                            InspectorRow(label: "Resource Fork", value: "\(formatBytes(UInt64(node.resourceForkSize))) (\(node.resourceForkSize) B)")
                            InspectorRow(label: "Resource Extents", value: "\(rsrcExtents.count) extent(s)")
                        }
                    }

                    let flagLabels = node.finderFlags.labels
                    if !flagLabels.isEmpty || node.isLocked {
                        InspectorSection(title: "Finder Flags") {
                            Text((flagLabels + (node.isLocked ? ["Locked"] : [])).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    InspectorSection(title: "Volume Metadata") {
                        InspectorRow(label: "Volume Name", value: volume.mdb.volumeName)
                        InspectorRow(label: "Block Size", value: "\(volume.mdb.allocationBlockSize) bytes")
                        InspectorRow(label: "Alloc Blocks", value: "\(volume.mdb.allocationBlockCount)")
                        InspectorRow(label: "Total Files", value: "\(volume.mdb.totalFileCount)")
                        InspectorRow(label: "Total Folders", value: "\(volume.mdb.totalDirCount)")
                    }
                } else {
                    Text("Select a file or folder to inspect its Classic Mac metadata.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.35))
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            content
        }
    }
}

private struct InspectorRow: View {
    let label: String
    let value: String
    var monospaced: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(monospaced ? .system(size: 11, design: .monospaced) : .caption)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct ImagingBanner: View {
    let title: String
    let progress: DiscImageExporter.Progress
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.callout.weight(.medium))
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            ProgressView(value: progress.fractionCompleted)
            Text("\(formatBytes(progress.bytesCopied)) of \(formatBytes(progress.totalBytes))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: 460)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(NSColor.windowBackgroundColor)))
        .shadow(radius: 8)
    }
}

func formatBytes(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}
