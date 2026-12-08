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

// GeneralsX @feature iOS launcher 08/12/2026 (Ahmed Hasanen) The mod library, the iOS counterpart of
// the Android launcher's ModManager / ModImportService / ModPacker.
//
// Every mod is a folder under Documents/mods/ (visible in the Files app). The engine mounts the .big
// files of the folders listed in $GX_SETTINGS_DIR/mods_active.txt, highest priority first, with a
// "#profile <name>" line so a modded set keeps its own saves (GXManagedMods.h). Documents is used
// even when the game data is built into the IPA, because the app bundle is read-only.
//
// Imports are staged in mods/.installing/<uuid> and become visible only with a final rename, so a
// failed or cancelled import never leaves half a mod behind.

import Foundation

public struct InstalledMod: Identifiable, Equatable {
    public let name: String
    public let folder: URL
    public var enabled: Bool
    public let archiveCount: Int
    public let sizeBytes: UInt64
    public var id: String { name }
}

public enum ModImportError: Error, Equatable {
    /// RAR / 7z: iOS cannot open them; unpack on a computer first.
    case unsupportedFormat(String)
    /// A complete game was picked (INIZH.big inside), not a mod.
    case wholeGame
    /// Nothing the game can load: no .big and no Data / Art / Window folders.
    case noGameFiles
    case failed(String)
}

public enum ModStore {
    public static let packedLooseName = "!!loose_files.big"
    public static let activeListName = "mods_active.txt"
    static let gameFolders: Set<String> = ["data", "art", "window", "maps", "shaders", "movies", "audio", "fonts"]
    static let orderKey = "gx_mods_order"
    static let enabledKey = "gx_mods_enabled"

    public static func modsRoot(paths: LauncherPaths) -> URL {
        paths.documents.appendingPathComponent("mods", isDirectory: true)
    }

    // MARK: Listing

    public static func list(paths: LauncherPaths, defaults: UserDefaults = .standard) -> [InstalledMod] {
        let root = modsRoot(paths: paths)
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let names = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .filter { var dir: ObjCBool = false; return fm.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &dir) && dir.boolValue }

        let order = defaults.stringArray(forKey: orderKey) ?? []
        let enabled = Set(defaults.stringArray(forKey: enabledKey) ?? [])
        let sorted = names.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? Int.max, ib = order.firstIndex(of: b) ?? Int.max
            return ia != ib ? ia < ib : a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        return sorted.map { name in
            let folder = root.appendingPathComponent(name, isDirectory: true)
            let (count, size) = scan(folder)
            return InstalledMod(name: name, folder: folder, enabled: enabled.contains(name), archiveCount: count, sizeBytes: size)
        }
    }

    private static func scan(_ folder: URL) -> (Int, UInt64) {
        var count = 0
        var size: UInt64 = 0
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let url = e?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            size += UInt64(values?.fileSize ?? 0)
            let ext = url.pathExtension.lowercased()
            if ext == "big" || ext == "gib" { count += 1 }
        }
        return (count, size)
    }

    public static func saveOrder(_ mods: [InstalledMod], defaults: UserDefaults = .standard) {
        defaults.set(mods.map(\.name), forKey: orderKey)
        defaults.set(mods.filter(\.enabled).map(\.name), forKey: enabledKey)
    }

    public static func delete(_ mod: InstalledMod, defaults: UserDefaults = .standard) throws {
        try FileManager.default.removeItem(at: mod.folder)
        defaults.set((defaults.stringArray(forKey: enabledKey) ?? []).filter { $0 != mod.name }, forKey: enabledKey)
    }

    // MARK: Before Play

    /// Prepares the enabled mods (.gib renamed, loose files packed) and writes mods_active.txt, or
    /// deletes it when no mod is on. Returns the folders written, highest priority first.
    /// `extraFolders` (a voice pack) are mounted below every mod and need no profile of their own.
    @discardableResult
    public static func writeActiveList(paths: LauncherPaths, extraFolders: [URL] = [],
                                       defaults: UserDefaults = .standard) -> [URL] {
        let enabled = list(paths: paths, defaults: defaults).filter(\.enabled)
        let out = paths.settingsFile(activeListName)
        guard !enabled.isEmpty || !extraFolders.isEmpty else {
            try? FileManager.default.removeItem(at: out)
            return []
        }
        for mod in enabled {
            renameGibArchives(in: mod.folder)
            try? ensurePacked(mod.folder)
        }
        var text = enabled.isEmpty ? "" : "#profile \(profileName(enabled.map(\.name)))\n"
        for mod in enabled {
            text += mod.folder.path + "/\n"
        }
        for folder in extraFolders {
            text += folder.path + "/\n"
        }
        try? FileManager.default.createDirectory(at: paths.settingsDir, withIntermediateDirectories: true)
        try? text.write(to: out, atomically: true, encoding: .utf8)
        return enabled.map(\.folder) + extraFolders
    }

    static func profileName(_ names: [String]) -> String {
        let joined = names.joined(separator: " + ")
        var safe = String(joined.map { c -> Character in
            (c.isASCII && (c.isLetter || c.isNumber)) || " _+.-".contains(c) ? c : "_"
        })
        if safe.count > 60 { safe = String(safe.prefix(52)) + "_" + String(UInt32(truncatingIfNeeded: joined.hashValue), radix: 16) }
        return safe.hasPrefix(".") ? "_" + safe.dropFirst() : safe
    }

    // MARK: Importing

    /// Installs a .big / .gib / .zip as a new mod. `suggestedName` names the folder (else the file).
    public static func importFile(_ source: URL, suggestedName: String? = nil, paths: LauncherPaths,
                                  progress: ((Double) -> Void)? = nil,
                                  shouldContinue: (() -> Bool)? = nil,
                                  defaults: UserDefaults = .standard) throws -> String {
        let fm = FileManager.default
        let root = modsRoot(paths: paths)
        let staging = root.appendingPathComponent(".installing", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging.deletingLastPathComponent()) }

        let ext = source.pathExtension.lowercased()
        let baseName = sanitize(suggestedName ?? source.deletingPathExtension().lastPathComponent)
        var modRoot = staging

        switch ext {
        case "big", "gib":
            guard BigArchive.hasBigFHeader(source) else { throw ModImportError.failed("not a BIG archive") }
            if BigArchive.contains("Data\\INI\\GameData.ini", in: source) && source.lastPathComponent.lowercased() == "inizh.big" {
                throw ModImportError.wholeGame
            }
            let name = source.deletingPathExtension().lastPathComponent + ".big"
            try fm.copyItem(at: source, to: staging.appendingPathComponent(name))
            progress?(1)
        case "zip":
            do {
                try ZipReader.extract(source, to: staging, progress: { done, total in
                    if total > 0 { progress?(Double(done) / Double(total)) }
                }, shouldContinue: shouldContinue)
            } catch let error as ZipReader.ZipError {
                throw ModImportError.failed("\(error)")
            }
            // A zip that holds one folder: that folder is the mod.
            let top = try fm.contentsOfDirectory(atPath: staging.path).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
            if top.count == 1 {
                var dir: ObjCBool = false
                let only = staging.appendingPathComponent(top[0])
                if fm.fileExists(atPath: only.path, isDirectory: &dir), dir.boolValue,
                   !gameFolders.contains(top[0].lowercased()) {
                    modRoot = only
                }
            }
        case "rar", "7z":
            throw ModImportError.unsupportedFormat(ext.uppercased())
        default:
            throw ModImportError.unsupportedFormat(ext.isEmpty ? "?" : ext.uppercased())
        }

        if looksLikeWholeGame(modRoot) { throw ModImportError.wholeGame }
        renameGibArchives(in: modRoot)
        if scan(modRoot).0 == 0 && !hasGameFolder(modRoot, depth: 0) { throw ModImportError.noGameFiles }

        let target = uniqueFolder(in: root, named: baseName)
        try fm.moveItem(at: modRoot, to: target)
        // New mods go on top and start enabled.
        var order = defaults.stringArray(forKey: orderKey) ?? []
        order.removeAll { $0 == target.lastPathComponent }
        order.insert(target.lastPathComponent, at: 0)
        defaults.set(order, forKey: orderKey)
        var enabled = defaults.stringArray(forKey: enabledKey) ?? []
        enabled.append(target.lastPathComponent)
        defaults.set(enabled, forKey: enabledKey)
        return target.lastPathComponent
    }

    static func sanitize(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = cleaned.hasPrefix(".") ? "_" + cleaned.dropFirst() : cleaned
        return trimmed.isEmpty ? "Mod" : String(trimmed.prefix(80))
    }

    static func uniqueFolder(in root: URL, named name: String) -> URL {
        var candidate = root.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = root.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        return candidate
    }

    static func looksLikeWholeGame(_ dir: URL) -> Bool {
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        while let url = e?.nextObject() as? URL {
            let n = url.lastPathComponent.lowercased()
            if n == "inizh.big" || n == "windowzh.big" { return true }
        }
        return false
    }

    static func hasGameFolder(_ dir: URL, depth: Int) -> Bool {
        guard depth <= 3, let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else { return false }
        for c in children where (try? c.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if gameFolders.contains(c.lastPathComponent.lowercased()) || hasGameFolder(c, depth: depth + 1) { return true }
        }
        return false
    }

    // MARK: .gib and loose files (ModPacker.java)

    /// Some mods ship their archives as .gib, renamed back to .big by their own launcher.
    static func renameGibArchives(in dir: URL) {
        let fm = FileManager.default
        let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil)
        var gibs: [URL] = []
        while let url = e?.nextObject() as? URL {
            if url.pathExtension.lowercased() == "gib" { gibs.append(url) }
        }
        for gib in gibs {
            let big = gib.deletingPathExtension().appendingPathExtension("big")
            if !fm.fileExists(atPath: big.path) { try? fm.moveItem(at: gib, to: big) }
        }
    }

    /// Packs a mod's loose game folders (Data, Art, Window...) into !!loose_files.big, since the
    /// engine mounts archives only. Rebuilt when a loose file is newer than the archive.
    static func ensurePacked(_ modDir: URL) throws {
        var files: [(url: URL, name: String)] = []
        var newest = Date.distantPast
        let top = (try? FileManager.default.contentsOfDirectory(at: modDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for child in top {
            newest = max(newest, collectRoots(child, into: &files, depth: 0))
        }
        let packed = modDir.appendingPathComponent(packedLooseName)
        if files.isEmpty {
            try? FileManager.default.removeItem(at: packed)
            return
        }
        if let date = (try? packed.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, date >= newest {
            return
        }
        try writeBig(packed, files: files)
    }

    private static func collectRoots(_ dir: URL, into files: inout [(url: URL, name: String)], depth: Int) -> Date {
        let name = dir.lastPathComponent
        guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              !name.hasPrefix("."), name.lowercased() != "screenshots" else { return .distantPast }
        if gameFolders.contains(name.lowercased()) {
            return collect(dir, path: name, into: &files, depth: 0)
        }
        var newest = Date.distantPast
        if depth < 3 {
            for c in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                newest = max(newest, collectRoots(c, into: &files, depth: depth + 1))
            }
        }
        return newest
    }

    private static func collect(_ dir: URL, path: String, into files: inout [(url: URL, name: String)], depth: Int) -> Date {
        var newest = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        guard depth <= 16 else { return newest }
        for c in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? [] {
            let childPath = path + "\\" + c.lastPathComponent
            let values = try? c.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                newest = max(newest, collect(c, path: childPath, into: &files, depth: depth + 1))
            } else {
                let ext = c.pathExtension.lowercased()
                if ext != "big" && ext != "gib" {
                    files.append((c, childPath))
                    newest = max(newest, values?.contentModificationDate ?? .distantPast)
                }
            }
        }
        return newest
    }

    /// BIGF: "BIGF", archive size (little-endian), file count and header size (big-endian), then per
    /// file its offset and size (big-endian) and zero-terminated path; the data after that.
    static func writeBig(_ out: URL, files: [(url: URL, name: String)]) throws {
        let fm = FileManager.default
        let encoded = files.map { Data($0.name.utf8) }
        var header = 16
        for e in encoded { header += 8 + e.count + 1 }
        let sizes: [UInt64] = files.map { file in
            let attributes = (try? fm.attributesOfItem(atPath: file.url.path)) ?? [:]
            return (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        }
        let total = UInt64(header) + sizes.reduce(0, +)
        guard total <= 0x7fff_ffff else { throw ModImportError.failed("loose files too large to pack") }

        let temp = out.appendingPathExtension("tmp")
        fm.createFile(atPath: temp.path, contents: nil)
        let h = try FileHandle(forWritingTo: temp)
        var head = Data("BIGF".utf8)
        head.append(le32(UInt32(total)))
        head.append(be32(UInt32(files.count)))
        head.append(be32(UInt32(header)))
        var offset = UInt64(header)
        for (i, e) in encoded.enumerated() {
            head.append(be32(UInt32(offset)))
            head.append(be32(UInt32(sizes[i])))
            head.append(e)
            head.append(0)
            offset += sizes[i]
        }
        h.write(head)
        for f in files {
            let input = try FileHandle(forReadingFrom: f.url)
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { h.write(chunk) }
            try input.close()
        }
        try h.close()
        try? fm.removeItem(at: out)
        try fm.moveItem(at: temp, to: out)
    }

    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func be32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }
}
