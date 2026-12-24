import Foundation
import DiskArbitration
import IOKit
import IOKit.storage

/// Metadata describing an optical disc (CD / DVD / BD) currently inserted in a drive.
public struct OpticalDiscInfo: Identifiable, Equatable, Sendable {
    public var id: String { bsdName }
    public let bsdName: String          // e.g. "disk4"
    public let rawDevicePath: String    // e.g. "/dev/rdisk4"
    public let mediaType: String        // e.g. "CD-ROM", "DVD-ROM"
    public let deviceModel: String      // e.g. "Apple USB SuperDrive"
    public let volumeName: String?      // e.g. "SPONGEBOB" (often the ISO 9660 side)
    public let mountedVolumeKind: String? // e.g. "cd9660"
    public let mountPath: String?       // e.g. "/Volumes/SPONGEBOB"
    public let mediaSize: UInt64
    public let blockSize: UInt64
    public let isMounted: Bool

    public var displayTitle: String {
        if let vol = volumeName, !vol.isEmpty {
            return vol
        }
        return "\(mediaType) (\(bsdName))"
    }

    public var isISO9660Mounted: Bool {
        guard isMounted, let kind = mountedVolumeKind?.lowercased() else { return false }
        return kind.contains("cd9660") || kind.contains("iso") || kind.contains("udf")
    }
}

/// Discovers and monitors physical optical drives using IOKit + DiskArbitration,
/// and handles unmounting auto-mounted ISO 9660 volumes so the HFS side of Hybrid CDs can be read.
@MainActor
public final class OpticalDriveManager: ObservableObject {
    @Published public private(set) var discs: [OpticalDiscInfo] = []

    private var daSession: DASession?
    private let daQueue = DispatchQueue(label: "com.cmde.diskarbitration", qos: .utility)

    public init() {
        refresh()
        startMonitoring()
    }

    deinit {
        if let session = daSession {
            DASessionSetDispatchQueue(session, nil)
        }
    }

    public func refresh() {
        let found = Self.discoverOpticalDiscs()
        self.discs = found
    }

    private func startMonitoring() {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
        self.daSession = session

        let context = Unmanaged.passUnretained(self).toOpaque()

        let appeared: DADiskAppearedCallback = { _, ctx in
            guard let ctx = ctx else { return }
            let mgr = Unmanaged<OpticalDriveManager>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                mgr.refresh()
            }
        }
        let disappeared: DADiskDisappearedCallback = { _, ctx in
            guard let ctx = ctx else { return }
            let mgr = Unmanaged<OpticalDriveManager>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                mgr.refresh()
            }
        }
        let changed: DADiskDescriptionChangedCallback = { _, _, ctx in
            guard let ctx = ctx else { return }
            let mgr = Unmanaged<OpticalDriveManager>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                mgr.refresh()
            }
        }

        DARegisterDiskAppearedCallback(session, nil, appeared, context)
        DARegisterDiskDisappearedCallback(session, nil, disappeared, context)
        DARegisterDiskDescriptionChangedCallback(session, nil, nil, changed, context)
        DASessionSetDispatchQueue(session, daQueue)
    }

    /// Unmounts all mounted partitions on a disc (e.g. the ISO 9660 side of a Hybrid CD) WITHOUT ejecting it.
    public func unmountWholeDisc(bsdName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guard let session = DASessionCreate(kCFAllocatorDefault) else {
                continuation.resume(throwing: CMDEError.unmountFailed("Unable to create DiskArbitration session."))
                return
            }
            DASessionSetDispatchQueue(session, daQueue)

            guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else {
                DASessionSetDispatchQueue(session, nil)
                continuation.resume(throwing: CMDEError.unmountFailed("Device '\(bsdName)' not found."))
                return
            }

            final class Box: @unchecked Sendable {
                let continuation: CheckedContinuation<Void, Error>
                let session: DASession
                init(_ c: CheckedContinuation<Void, Error>, _ s: DASession) {
                    self.continuation = c
                    self.session = s
                }
            }
            let box = Box(continuation, session)
            let ptr = Unmanaged.passRetained(box).toOpaque()

            let callback: DADiskUnmountCallback = { _, dissenter, ctx in
                guard let ctx = ctx else { return }
                let box = Unmanaged<Box>.fromOpaque(ctx).takeRetainedValue()
                DASessionSetDispatchQueue(box.session, nil)
                if let dissenter = dissenter {
                    let status = DADissenterGetStatus(dissenter)
                    let msg = (DADissenterGetStatusString(dissenter) as String?) ?? String(format: "Status 0x%08X", status)
                    box.continuation.resume(throwing: CMDEError.unmountFailed(msg))
                } else {
                    box.continuation.resume()
                }
            }

            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), callback, ptr)
        }
        refresh()
    }

    /// Ejects the optical disc from the drive.
    public func ejectDisc(bsdName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            guard let session = DASessionCreate(kCFAllocatorDefault) else {
                continuation.resume(throwing: CMDEError.unmountFailed("Unable to create DiskArbitration session."))
                return
            }
            DASessionSetDispatchQueue(session, daQueue)

            guard let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName) else {
                DASessionSetDispatchQueue(session, nil)
                continuation.resume(throwing: CMDEError.unmountFailed("Device '\(bsdName)' not found."))
                return
            }

            final class Box: @unchecked Sendable {
                let continuation: CheckedContinuation<Void, Error>
                let session: DASession
                init(_ c: CheckedContinuation<Void, Error>, _ s: DASession) {
                    self.continuation = c
                    self.session = s
                }
            }
            let box = Box(continuation, session)
            let ptr = Unmanaged.passRetained(box).toOpaque()

            let callback: DADiskEjectCallback = { _, dissenter, ctx in
                guard let ctx = ctx else { return }
                let box = Unmanaged<Box>.fromOpaque(ctx).takeRetainedValue()
                DASessionSetDispatchQueue(box.session, nil)
                if let dissenter = dissenter {
                    let status = DADissenterGetStatus(dissenter)
                    let msg = (DADissenterGetStatusString(dissenter) as String?) ?? String(format: "Status 0x%08X", status)
                    box.continuation.resume(throwing: CMDEError.unmountFailed("Could not eject disc: \(msg)"))
                } else {
                    box.continuation.resume()
                }
            }

            DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), callback, ptr)
        }
        refresh()
    }

    /// Fallback helper when `/dev/rdiskN` requires administrator privileges on macOS:
    /// prompts for macOS admin authorization to copy the raw disc into a local `.iso` / `.cdr` image.
    public nonisolated static func imageDiscWithAdminPrompt(rawDevicePath: String, destinationURL: URL) async throws {
        // Strict validation: only allow /dev/rdisk<digits>
        let pattern = #"^/dev/rdisk[0-9]+$"#
        guard rawDevicePath.range(of: pattern, options: .regularExpression) != nil else {
            throw CMDEError.extractionFailed("Invalid raw device path '\(rawDevicePath)'.")
        }

        let escapedDest = destinationURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let shellCmd = "/bin/dd if='\(rawDevicePath)' of='\(escapedDest)' bs=1m"
        let escapedForAppleScript = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", script]
                let errPipe = Pipe()
                proc.standardError = errPipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Authorization failed."
                        if errStr.lowercased().contains("user canceled") || errStr.contains("-128") {
                            continuation.resume(throwing: CMDEError.cancelled)
                        } else {
                            continuation.resume(throwing: CMDEError.extractionFailed(errStr))
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - IOKit + DiskArbitration Discovery

    public nonisolated static func discoverOpticalDiscs() -> [OpticalDiscInfo] {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return [] }

        // Gather all mounted volumes via FileManager + DA to associate mount points with whole optical discs
        let mediaClasses: [(className: String, label: String)] = [
            ("IOCDMedia", "CD-ROM"),
            ("IODVDMedia", "DVD-ROM"),
            ("IOBDMedia", "Blu-ray")
        ]

        var seenBSD = Set<String>()
        var results: [OpticalDiscInfo] = []

        for (className, label) in mediaClasses {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }

                guard let bsdName = copyIORegistryString(service, key: kIOBSDNameKey) else { continue }
                // Only keep whole-disc media nodes (e.g. "disk4", not "disk4s1")
                if bsdName.contains("s"), let idx = bsdName.firstIndex(of: "s"), bsdName[bsdName.index(after: idx)...].allSatisfy(\.isNumber) {
                    continue
                }
                guard !seenBSD.contains(bsdName) else { continue }
                seenBSD.insert(bsdName)

                let mediaSize = copyIORegistryUInt64(service, key: kIOMediaSizeKey) ?? 0
                let blockSize = copyIORegistryUInt64(service, key: kIOMediaPreferredBlockSizeKey) ?? 2048

                let info = buildOpticalInfo(
                    session: session,
                    bsdName: bsdName,
                    mediaType: label,
                    mediaSize: mediaSize,
                    blockSize: blockSize
                )
                results.append(info)
            }
        }

        return results.sorted { $0.bsdName < $1.bsdName }
    }

    private nonisolated static func buildOpticalInfo(
        session: DASession,
        bsdName: String,
        mediaType: String,
        mediaSize: UInt64,
        blockSize: UInt64
    ) -> OpticalDiscInfo {
        var deviceModel = "Optical Drive"
        var volumeName: String?
        var volumeKind: String?
        var mountPath: String?
        var isMounted = false

        if let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, bsdName),
           let desc = DADiskCopyDescription(disk) as? [String: Any] {
            let vendor = (desc[kDADiskDescriptionDeviceVendorKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let combined = [vendor, model].filter { !$0.isEmpty }.joined(separator: " ")
            if !combined.isEmpty {
                deviceModel = combined
            }
            if let vName = desc[kDADiskDescriptionVolumeNameKey as String] as? String {
                volumeName = vName
            }
            if let vKind = desc[kDADiskDescriptionVolumeKindKey as String] as? String {
                volumeKind = vKind
            }
            if let vPath = desc[kDADiskDescriptionVolumePathKey as String] as? URL {
                mountPath = vPath.path
                isMounted = true
            }
        }

        // If the whole disc isn't mounted directly, check partitions like diskNs0..diskNs8 (Hybrid CDs often mount diskNs1 as ISO 9660)
        if !isMounted {
            for slice in 0 ... 8 {
                let sliceName = "\(bsdName)s\(slice)"
                if let sliceDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, sliceName),
                   let sliceDesc = DADiskCopyDescription(sliceDisk) as? [String: Any],
                   let vPath = sliceDesc[kDADiskDescriptionVolumePathKey as String] as? URL {
                    mountPath = vPath.path
                    isMounted = true
                    if volumeName == nil {
                        volumeName = sliceDesc[kDADiskDescriptionVolumeNameKey as String] as? String
                    }
                    if volumeKind == nil {
                        volumeKind = sliceDesc[kDADiskDescriptionVolumeKindKey as String] as? String
                    }
                    break
                }
            }
        }

        return OpticalDiscInfo(
            bsdName: bsdName,
            rawDevicePath: "/dev/r\(bsdName)",
            mediaType: mediaType,
            deviceModel: deviceModel,
            volumeName: volumeName,
            mountedVolumeKind: volumeKind,
            mountPath: mountPath,
            mediaSize: mediaSize,
            blockSize: blockSize,
            isMounted: isMounted
        )
    }

    private nonisolated static func copyIORegistryString(_ entry: io_registry_entry_t, key: String) -> String? {
        guard let cfVal = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return cfVal as? String
    }

    private nonisolated static func copyIORegistryUInt64(_ entry: io_registry_entry_t, key: String) -> UInt64? {
        guard let cfVal = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return (cfVal as? NSNumber)?.uint64Value
    }
}
