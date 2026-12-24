import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CMDECore

final class CMDEAppDelegate: NSObject, NSApplicationDelegate {
    var onOpenFiles: (([URL]) -> Void)?
    var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let handler = onOpenFiles {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct CMDEApp: App {
    @NSApplicationDelegateAdaptor(CMDEAppDelegate.self) private var appDelegate
    @StateObject private var vm = CMDEViewModel()

    var body: some Scene {
        WindowGroup {
            MainWindowView(vm: vm)
                .frame(minWidth: 920, minHeight: 580)
                .onAppear {
                    appDelegate.onOpenFiles = { urls in
                        if let first = urls.first {
                            vm.openImageFile(url: first)
                        }
                    }
                    if let first = appDelegate.pendingURLs.first {
                        appDelegate.pendingURLs.removeAll()
                        vm.openImageFile(url: first)
                    }
                    // Support launching with a file argument from CLI/Finder
                    let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
                    if let firstArg = args.first, FileManager.default.fileExists(atPath: firstArg) {
                        vm.openImageFile(url: URL(fileURLWithPath: firstArg))
                    }
                }
                .sheet(isPresented: $vm.showExtractionSheet) {
                    ExtractionSheet(vm: vm)
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Disc Image…") {
                    vm.presentOpenImagePanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("Disc") {
                Button("Refresh Optical Drives") {
                    vm.driveManager.refresh()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Extract All Files…") {
                    vm.beginExtractAll()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(vm.volume == nil)

                Button("Extract Selected Files…") {
                    vm.beginExtractSelected()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(vm.volume == nil || vm.selectedCNIDs.isEmpty)

                Divider()

                Button("Save Classic HFS Volume Image (.dsk)…") {
                    vm.exportHFSPartitionImage()
                }
                .disabled(vm.volume == nil)

                Button("Save Full Disc Image (.iso)…") {
                    vm.exportFullDiscImage()
                }
                .disabled(vm.scanResult == nil)
            }
            CommandGroup(after: .sidebar) {
                Button(vm.showInspector ? "Hide File Inspector" : "Show File Inspector") {
                    vm.showInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: .command)
            }
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var vm: CMDEViewModel
    @State private var isDropTargeted = false

    var body: some View {
        NavigationView {
            SidebarView(vm: vm)
            ContentBrowserView(vm: vm)
        }
        .navigationTitle(windowTitle)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var droppedURL: URL?
                if let data = item as? Data {
                    droppedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    droppedURL = url
                }
                if let url = droppedURL {
                    Task { @MainActor in
                        vm.openImageFile(url: url)
                    }
                }
            }
            return true
        }
    }

    private var windowTitle: String {
        if let vol = vm.volume {
            return "CMDE — \(vol.mdb.volumeName)"
        }
        return "Classic Mac Disc Extractor (CMDE)"
    }
}
