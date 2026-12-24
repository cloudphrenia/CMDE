import SwiftUI
import CMDECore

struct SidebarView: View {
    @ObservedObject var vm: CMDEViewModel

    var body: some View {
        List {
            // MARK: Optical Drives
            Section {
                if vm.driveManager.discs.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "opticaldiscdrive")
                            .foregroundStyle(.secondary)
                        Text("No optical discs detected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(vm.driveManager.discs) { disc in
                        OpticalDiscRow(disc: disc, isActive: vm.activeSource == .optical(disc)) {
                            vm.openOpticalDisc(disc)
                        } onEject: {
                            vm.ejectOpticalDisc(disc)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Optical Drives")
                    Spacer()
                    Button {
                        vm.driveManager.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .help("Refresh optical drives (⌘R)")
                }
            }

            // MARK: Disc Images
            Section {
                Button {
                    vm.presentOpenImagePanel()
                } label: {
                    Label("Open Disc Image…", systemImage: "plus.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 2)

                ForEach(vm.openedImages) { item in
                    Button {
                        vm.openImageFile(url: item.url)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "opticaldisc")
                                .foregroundStyle(vm.activeSource == .image(item.url) ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.url.deletingLastPathComponent().lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(vm.activeSource == .image(item.url) ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Disc Images")
            }

            // MARK: Disc Layout / Partitions
            if let scan = vm.scanResult {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: scan.isHybridDisc ? "square.stack.3d.up.fill" : "externaldrive.fill")
                                .foregroundStyle(scan.isHybridDisc ? .orange : .blue)
                            Text(scan.formatSummary)
                                .font(.caption.weight(.semibold))
                        }
                        if scan.hasISO9660 {
                            Text("ISO 9660: \(scan.iso9660VolumeID ?? "Present")")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let rawMode = scan.rawSectorMode {
                            Text(rawMode)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    ForEach(scan.partitions) { part in
                        Button {
                            if part.isReadableHFS {
                                vm.selectPartition(part)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: part.isReadableHFS ? "internaldrive.fill" : "internaldrive")
                                    .foregroundStyle(vm.selectedPartition?.id == part.id ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(part.volumeName.isEmpty ? part.partitionName : part.volumeName)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Text("\(part.partitionType) · \(ByteCountFormatter.string(fromByteCount: Int64(part.byteLength), countStyle: .file))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(vm.selectedPartition?.id == part.id ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!part.isReadableHFS)
                    }
                } header: {
                    Text("Disc Volumes")
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 230, idealWidth: 250, maxWidth: 320)
    }
}

private struct OpticalDiscRow: View {
    let disc: OpticalDiscInfo
    let isActive: Bool
    let onOpen: () -> Void
    let onEject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "opticaldiscdrive.fill")
                    .foregroundStyle(isActive ? Color.accentColor : .primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(disc.displayTitle)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text("\(disc.deviceModel) · \(disc.bsdName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button(action: onEject) {
                    Image(systemName: "eject.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Eject disc")
            }

            HStack(spacing: 6) {
                if disc.isISO9660Mounted {
                    Text("ISO Mounted")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.18)))
                        .foregroundStyle(.orange)
                } else if disc.isMounted {
                    Text("Mounted")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.green.opacity(0.18)))
                        .foregroundStyle(.green)
                }

                Spacer()

                Button(disc.isMounted ? "Unmount & Scan" : "Scan HFS") {
                    onOpen()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isActive ? Color.accentColor.opacity(0.12) : Color(NSColor.controlBackgroundColor).opacity(0.5))
        )
    }
}
