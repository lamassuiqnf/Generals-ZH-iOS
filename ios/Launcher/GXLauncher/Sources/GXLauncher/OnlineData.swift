/*
**	Command & Conquer Generals Zero Hour(tm)
**	Copyright 2025 Electronic Arts Inc.
**
**	This program is free software: you can redistribute it and/or modify
**	it under the terms of the GNU General Public License as published by
**	the Free Software Foundation, either version 3 of the License, or
**	(at your option) any later version.
**
**	This program is distributed in the hope that it will be useful,
**	but WITHOUT ANY WARRANTY; without even the implied warranty of
**	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
**	GNU General Public License for more details.
**
**	You should have received a copy of the GNU General Public License
**	along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// GeneralsX @feature iOS launcher 08/12/2026 (Ahmed Hasanen) GeneralsOnline game data: the community
// patch every online game is played with and the community maps those games use, as the Android
// launcher's "Online game data" (DataPackInstaller.java). The IPA carries the version current at
// build time (GameSupport/OnlineData, package-ios-ipa.sh); on each launch the launcher reads
// GeneralsOnline's manifest and, when it names another version, downloads the package, checks its
// SHA-256 and keeps GeneralsOnlineGameData/ and Maps/ from it. On Play the active copy (downloaded
// or bundled) is installed where the engine reads it: the patch through CommunityPatch, the maps
// into <user data>/Maps -- only files this installed, so the player's own maps are never touched.

#if canImport(UIKit) && os(iOS)
import Foundation
import CryptoKit
import GXLauncherCore

enum OnlineData {
    static let manifestURL = URL(string: "https://cdn.playgenerals.online/manifest.json")!
    static let patchName = "500_900_CommunityPatch_CoreINI.big"
    private static let downloadedForBundleKey = "gx_online_data_for_bundle"
    private static let installedMapsKey = "gx_online_maps_installed"

    /// What the IPA carries.
    static var bundleDir: URL {
        Bundle.main.bundleURL.appendingPathComponent("GameSupport/OnlineData", isDirectory: true)
    }

    /// Downloaded updates: Library/Application Support/GeneralsX/OnlineData/current.
    static var storeDir: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/GeneralsX/OnlineData", isDirectory: true)
    }
    static var downloadedDir: URL { storeDir.appendingPathComponent("current", isDirectory: true) }

    static func version(in dir: URL) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent("VERSION"), encoding: .utf8) else { return nil }
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    static var bundledVersion: String? { version(in: bundleDir) }

    /// The downloaded copy counts only while the IPA it was downloaded under is installed: a newer
    /// IPA brings newer data of its own, and the next check fetches again only if the server differs.
    static var activeDir: URL? {
        let fm = FileManager.default
        if let v = version(in: downloadedDir),
           UserDefaults.standard.string(forKey: downloadedForBundleKey) == (bundledVersion ?? ""),
           v != bundledVersion,
           fm.fileExists(atPath: downloadedDir.appendingPathComponent("GeneralsOnlineGameData/\(patchName)").path) {
            return downloadedDir
        }
        return bundledVersion != nil ? bundleDir : nil
    }

    static var activeVersion: String? { activeDir.flatMap { version(in: $0) } }

    static var activePatch: URL? {
        guard let dir = activeDir else { return nil }
        let url = dir.appendingPathComponent("GeneralsOnlineGameData/\(patchName)")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Installing (on Play)

    /// Copies the active maps into <user data>/Maps and removes maps an earlier version installed
    /// that the active one no longer has. Returns how many map files are in place.
    @discardableResult
    static func installMaps(userDataDir: URL) -> Int {
        let fm = FileManager.default
        let mapsTarget = userDataDir.appendingPathComponent("Maps", isDirectory: true)
        var wanted: [String] = []
        if let source = activeDir?.appendingPathComponent("Maps", isDirectory: true),
           let walker = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in walker {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let relative = String(file.path.dropFirst(source.path.count + 1))
                wanted.append(relative)
                let target = mapsTarget.appendingPathComponent(relative)
                if fm.fileExists(atPath: target.path), fm.contentsEqual(atPath: target.path, andPath: file.path) { continue }
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try? fm.copyItem(at: file, to: target)
            }
        }
        let previous = UserDefaults.standard.stringArray(forKey: installedMapsKey) ?? []
        let keep = Set(wanted)
        for relative in previous where !keep.contains(relative) {
            let target = mapsTarget.appendingPathComponent(relative)
            try? fm.removeItem(at: target)
            let folder = target.deletingLastPathComponent()
            if folder.path != mapsTarget.path,
               (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? fm.removeItem(at: folder)
            }
        }
        UserDefaults.standard.set(wanted, forKey: installedMapsKey)
        return wanted.count
    }

    // MARK: Updating

    struct Manifest {
        let version: String
        let downloadURL: URL
        let size: Int64
        let sha256: String
    }

    static func fetchManifest() async throws -> Manifest {
        var request = URLRequest(url: manifestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("GeneralsZH-iOS", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = (json["version"] as? String)?.trimmingCharacters(in: .whitespaces), !version.isEmpty,
              let link = (json["download_url"] as? String)?.trimmingCharacters(in: .whitespaces),
              link.hasPrefix("https://"), let url = URL(string: link),
              let sha = (json["sha256"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), sha.count == 64
        else { throw OnlineDataError.badManifest }
        return Manifest(version: version, downloadURL: url, size: (json["size"] as? NSNumber)?.int64Value ?? -1, sha256: sha)
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unpacks a verified package into the store and makes it the active copy.
    static func install(package zip: URL, version: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let staging = storeDir.appendingPathComponent(".staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        try ZipReader.extract(zip, to: staging, include: { name in
            name.hasPrefix("GeneralsOnlineGameData/") || name.hasPrefix("Maps/")
        })
        guard fm.fileExists(atPath: staging.appendingPathComponent("GeneralsOnlineGameData/\(patchName)").path) else {
            try? fm.removeItem(at: staging)
            throw OnlineDataError.noPatch
        }
        try version.write(to: staging.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try? fm.removeItem(at: downloadedDir)
        try fm.moveItem(at: staging, to: downloadedDir)
        UserDefaults.standard.set(bundledVersion ?? "", forKey: downloadedForBundleKey)
    }

    static func removeDownloaded() {
        try? FileManager.default.removeItem(at: downloadedDir)
    }
}

enum OnlineDataError: LocalizedError {
    case badManifest, checksum, noPatch, http(Int)
    var errorDescription: String? {
        switch self {
        case .badManifest: return "GeneralsOnline's manifest could not be read"
        case .checksum: return "the download is damaged (checksum mismatch)"
        case .noPatch: return "the package has no community patch"
        case .http(let code): return "server answered \(code)"
        }
    }
}

/// Runs the update check (once per launch, or from the button) and reports its state to the UI.
@MainActor
final class OnlineDataUpdater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = OnlineDataUpdater()

    enum State: Equatable {
        case idle, checking, downloading(Int), installing, upToDate, updated(String), failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var version: String? = OnlineData.activeVersion
    private var checkedThisLaunch = false
    private var continuation: CheckedContinuation<URL, Error>?

    func checkOnLaunch() {
        guard !checkedThisLaunch else { return }
        checkedThisLaunch = true
        check()
    }

    func check() {
        switch state {
        case .checking, .downloading, .installing: return
        default: break
        }
        state = .checking
        Task { await run() }
    }

    private func run() async {
        do {
            let manifest = try await OnlineData.fetchManifest()
            if manifest.version == OnlineData.activeVersion {
                state = .upToDate
                return
            }
            if manifest.version == OnlineData.bundledVersion {
                OnlineData.removeDownloaded()
                version = OnlineData.activeVersion
                state = .upToDate
                return
            }
            state = .downloading(0)
            let zip = try await download(manifest.downloadURL)
            defer { try? FileManager.default.removeItem(at: zip) }
            state = .installing
            let version = manifest.version
            try await Task.detached(priority: .utility) {
                guard try OnlineData.sha256(of: zip) == manifest.sha256 else { throw OnlineDataError.checksum }
                try OnlineData.install(package: zip, version: version)
            }.value
            self.version = OnlineData.activeVersion
            state = .updated(version)
            FileHandle.standardError.write("INFO: launcher: GeneralsOnline data updated to \(version)\n".data(using: .utf8)!)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func download(_ url: URL) async throws -> URL {
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            session.downloadTask(with: url).resume()
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let percent = Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)
        MainActor.assumeIsolated { self.state = .downloading(percent) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // The file at `location` is removed when this returns: move it first.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("gx-online-\(UUID().uuidString).zip")
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let result: Result<URL, Error>
        if status != 200 {
            result = .failure(OnlineDataError.http(status))
        } else {
            do {
                try FileManager.default.moveItem(at: location, to: kept)
                result = .success(kept)
            } catch {
                result = .failure(error)
            }
        }
        MainActor.assumeIsolated {
            self.continuation?.resume(with: result)
            self.continuation = nil
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            self.continuation?.resume(throwing: error)
            self.continuation = nil
        }
    }
}
#endif
