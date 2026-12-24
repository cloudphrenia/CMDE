import SwiftUI
import AppKit
import CMDECore

struct ExtractionSheet: View {
    @ObservedObject var vm: CMDEViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extract Classic Mac Files")
                        .font(.headline)
                    Text(targetSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            if let summary = vm.extractionSummary {
                ExtractionCompleteView(summary: summary) {
                    NSWorkspace.shared.activateFileViewerSelecting([summary.destinationURL])
                } onDone: {
                    dismiss()
                }
            } else if vm.isExtracting {
                ExtractionProgressView(progress: vm.extractionProgress) {
                    vm.cancelActiveOperation()
                }
            } else {
                // Format selection
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fork & Metadata Format")
                        .font(.subheadline.weight(.semibold))

                    ForEach(ExtractionFormat.allCases) { format in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: vm.extractionOptions.format == format ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(vm.extractionOptions.format == format ? Color.accentColor : .secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.displayName)
                                    .font(.callout.weight(.medium))
                                Text(format.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(vm.extractionOptions.format == format ? Color.accentColor.opacity(0.1) : Color(NSColor.controlBackgroundColor).opacity(0.6))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            vm.extractionOptions.format = format
                        }
                    }
                }

                // Options checkboxes
                VStack(alignment: .leading, spacing: 6) {
                    Text("Options")
                        .font(.subheadline.weight(.semibold))
                    Toggle("Preserve original creation & modification dates", isOn: $vm.extractionOptions.preserveTimestamps)
                    Toggle("Include invisible Classic Mac files", isOn: $vm.extractionOptions.includeInvisibleFiles)
                    Toggle("Include classic Desktop DB / Desktop DF / Icon files", isOn: $vm.extractionOptions.includeClassicSystemFiles)
                    if vm.extractionTargets.count == 1 && vm.extractionTargets.first?.cnid == HFSVolume.rootFolderCNID {
                        Toggle("Create volume subfolder in destination", isOn: $vm.extractionOptions.createRootVolumeFolder)
                    }
                }
                .font(.callout)

                if let err = vm.extractionError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Divider()

                HStack {
                    Spacer()
                    Button("Cancel") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("Choose Destination & Extract…") {
                        vm.chooseDestinationAndExtract()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var targetSummary: String {
        if vm.extractionTargets.count == 1, let single = vm.extractionTargets.first {
            if single.cnid == HFSVolume.rootFolderCNID {
                return "Entire volume '\(single.name)'"
            }
            return "Item: '\(single.name)'"
        }
        return "\(vm.extractionTargets.count) selected items"
    }
}

private struct ExtractionProgressView: View {
    let progress: ExtractionProgress?
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let prog = progress {
                ProgressView(value: prog.fractionCompleted)
                HStack {
                    Text(prog.currentItem)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(prog.filesCompleted) / \(prog.totalFiles) files")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text("\(formatBytes(prog.bytesWritten)) of \(formatBytes(prog.totalBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Preparing extraction…")
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 8)
    }
}

private struct ExtractionCompleteView: View {
    let summary: ExtractionSummary
    let onReveal: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: summary.warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(summary.warnings.isEmpty ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Extraction Complete")
                        .font(.headline)
                    Text("\(summary.filesExtracted) files, \(summary.foldersCreated) folders extracted")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Data forks: \(formatBytes(summary.dataBytesExtracted))")
                Text("Resource forks: \(formatBytes(summary.resourceBytesExtracted))")
                Text("Saved to: \(summary.destinationURL.path)")
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.controlBackgroundColor)))

            if !summary.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Warnings (\(summary.warnings.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(summary.warnings, id: \.self) { warning in
                                Text("• \(warning)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxHeight: 100)
                }
            }

            Divider()

            HStack {
                Button("Reveal in Finder", action: onReveal)
                    .buttonStyle(.bordered)
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
