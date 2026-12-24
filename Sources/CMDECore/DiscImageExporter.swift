import Foundation

/// Exports an HFS partition (`.dsk` / `.hfv` for classic Mac emulators) or a full logical disc image (`.iso` / `.cdr`).
public enum DiscImageExporter {
    public struct Progress: Sendable {
        public let bytesCopied: UInt64
        public let totalBytes: UInt64

        public init(bytesCopied: UInt64, totalBytes: UInt64) {
            self.bytesCopied = bytesCopied
            self.totalBytes = totalBytes
        }

        public var fractionCompleted: Double {
            guard totalBytes > 0 else { return 0 }
            return min(1.0, Double(bytesCopied) / Double(totalBytes))
        }
    }

    /// Streams bytes from a `BlockSource` (e.g. a sliced HFS partition or full disc) to `destinationURL`.
    public static func export(
        source: BlockSource,
        to destinationURL: URL,
        chunkSize: Int = 1024 * 1024,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw CMDEError.extractionFailed("Unable to create image file at '\(destinationURL.path)'")
        }

        let fh = try FileHandle(forWritingTo: destinationURL)
        var completed = false
        defer {
            try? fh.close()
            if !completed {
                try? fm.removeItem(at: destinationURL)
            }
        }

        let total = source.totalSize
        var offset: UInt64 = 0
        while offset < total {
            if isCancelled() {
                throw CMDEError.cancelled
            }
            let toRead = Int(min(UInt64(chunkSize), total - offset))
            let chunk = try source.read(offset: offset, count: toRead)
            try fh.write(contentsOf: chunk)
            offset += UInt64(chunk.count)
            onProgress(Progress(bytesCopied: offset, totalBytes: total))
        }

        try fh.close()
        completed = true
    }
}
