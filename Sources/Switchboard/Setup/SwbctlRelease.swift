import CryptoKit
import Foundation

/// The one swbctl release this app sets servers up with: `ReleasePin`, the same pin as the
/// Linux app's `swbctl.lock` (and the one Update server installs). The file is fetched from the
/// release on GitHub once, checked against the pinned size and SHA-256, and kept in Caches; a
/// file that doesn't match is removed and never used.
enum SwbctlRelease {
    static var version: String { ReleasePin.version }
    static var repo: String { ReleasePin.repo }
    static var assets: [String: (sha256: String, size: Int64)] {
        Dictionary(uniqueKeysWithValues: ReleasePin.arches.compactMap { a in
            ReleasePin.assets[ReleasePin.assetName(a)].map { (a, ($0.sha256, $0.size)) }
        })
    }

    static func assetName(_ arch: String) -> String { ReleasePin.assetName(arch) }

    static func url(_ arch: String) -> URL { ReleasePin.url(assetName(arch)) }

    static var releasePage: URL { URL(string: "https://github.com/\(repo)/releases/tag/v\(version)")! }

    /// `uname -m` → the release's name for the CPU, or nil for one there is no build for.
    static func arch(uname: String) -> String? {
        switch uname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "x86_64", "amd64": return "amd64"
        case "aarch64", "arm64": return "arm64"
        default: return nil
        }
    }

    static func cacheFile(_ arch: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("com.beyondrealitystudio.switchboard.mac/swbctl/\(version)/\(assetName(arch))")
    }

    static func sha256(of file: URL) throws -> String {
        let h = FileHandle(forReadingAtPath: file.path)
        guard let h else { throw CocoaError(.fileReadNoSuchFile) }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The file in Caches, when it's there and still matches the pin.
    static func verified(_ arch: String) -> URL? {
        guard let want = assets[arch] else { return nil }
        let f = cacheFile(arch)
        guard let size = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? Int64, size == want.size,
              (try? sha256(of: f)) == want.sha256 else { return nil }
        return f
    }

    enum FetchError: LocalizedError {
        case noBuild(String), mismatch, http(Int)
        var errorDescription: String? {
            switch self {
            case .noBuild(let a): return "There's no Switchboard build for this computer's processor (\(a)): it needs 64-bit Intel/AMD or ARM."
            case .mismatch: return "The download didn't match the release's checksum, so it was thrown away. Try again; if it keeps happening, download it by hand."
            case .http(let c): return "GitHub answered \(c) for the release download."
            }
        }
    }

    /// The verified file, downloading it first when it isn't cached. `progress` gets bytes.
    static func fetch(_ arch: String, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        if let f = verified(arch) { return f }
        guard let want = assets[arch] else { throw FetchError.noBuild(arch) }
        let dest = cacheFile(arch)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let delegate = ProgressDelegate(total: want.size, progress: progress)
        // (its own session: GitHub redirects release downloads to its file host)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (tmp, response) = try await session.download(from: url(arch))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw FetchError.http(http.statusCode) }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        guard verified(arch) != nil else {
            try? FileManager.default.removeItem(at: dest)
            throw FetchError.mismatch
        }
        return dest
    }

    private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let total: Int64
        let progress: @Sendable (Int64, Int64) -> Void
        init(total: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void) { self.total = total; self.progress = progress }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : total)
        }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
