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

// GeneralsX @feature iOS launcher 07/12/2026 (Ahmed Hasanen) What this edition adds to the SwiftUI
// launcher:
//   - Language: one choice for the game text AND this launcher. Community packs ship inside the app
//     (<App>.app/Languages/<lang>/generals.str); the engine gets the chosen pack by absolute path
//     (GENERALSX_TEXT_LANGUAGE + GENERALSX_TEXT_FILE, GameText.cpp).
//   - Community Patch 2 (TheSuperHackers/GeneralsGamePatch2), the data patch GeneralsOnline uses,
//     taken from the GeneralsOnline package (OnlineData.swift; GameSupport/OnlineData, deep enough that the engine archive scan skips it) and switched on/off (ArchiveFileSystem.cpp mounts it from
//     <user data>/GeneralsOnlineGameData unless gx_no_community_patch.txt is present).
//   - GeneralsOnline sign-in / sign-up (the website login-code flow of the PC client and the Android
//     launcher), writing the session marker GeneralsOnline_AndroidGlue.cpp reads.
//   - About: developer credits.

#if canImport(UIKit) && os(iOS)
import Foundation
import SwiftUI
import UIKit
import CryptoKit

// MARK: - Language (game text + launcher)

enum GameLanguage {
    static let prefKey = "gx_game_text_language"

    /// The chosen language token ("english" when none).
    static var current: String {
        let t = UserDefaults.standard.string(forKey: prefKey) ?? ""
        return t.isEmpty ? "english" : t
    }

    static func select(_ token: String?) {
        if let token, !token.isEmpty, token != "english" {
            UserDefaults.standard.set(token, forKey: prefKey)
        } else {
            UserDefaults.standard.removeObject(forKey: prefKey)
        }
    }

    static func isRightToLeft(_ token: String) -> Bool { token == "arabic" || token == "persian" }

    static func displayName(_ token: String) -> String {
        let names: [String: String] = [
            "english": "English", "german": "Deutsch", "french": "Français", "spanish": "Español",
            "italian": "Italiano", "polish": "Polski", "brazilian": "Português (BR)", "russian": "Русский",
            "korean": "한국어", "chinese": "中文", "ukrainian": "Українська", "interslavic": "Medžuslovjansky",
            "arabic": "العربية", "persian": "فارسی", "indonesian": "Bahasa Indonesia",
        ]
        return names[token] ?? token.capitalized
    }

    private static func find(_ name: String, in dir: URL?) -> URL? {
        guard let dir, let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        guard let hit = entries.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return dir.appendingPathComponent(hit)
    }

    static var bundledPacksDir: URL { Bundle.main.bundleURL.appendingPathComponent("Languages", isDirectory: true) }
    static var documentsDir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// The .str of a pack: one the player put in Documents/data/<lang>/ wins over the built-in one.
    static func packFile(_ token: String) -> URL? {
        if let own = find("generals.str", in: find(token, in: find("data", in: documentsDir))) { return own }
        return find("generals.str", in: find(token, in: bundledPacksDir))
    }

    /// Official languages from the game data (<Lang>ZH.big) plus every pack, English first.
    static func available(dataFolder: URL?) -> [String] {
        let official: Set<String> = ["english", "german", "french", "spanish", "italian", "polish",
                                     "brazilian", "korean", "chinese", "russian"]
        var found: [String] = ["english"]
        if let dataFolder, let entries = try? FileManager.default.contentsOfDirectory(atPath: dataFolder.path) {
            for entry in entries.sorted() {
                let lower = entry.lowercased()
                guard lower.hasSuffix("zh.big"), lower.count > 6 else { continue }
                let token = String(lower.dropLast(6))
                if official.contains(token), !found.contains(token) { found.append(token) }
            }
        }
        var packs: Set<String> = []
        for dir in [bundledPacksDir, find("data", in: documentsDir)].compactMap({ $0 }) {
            for sub in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
                let token = sub.lowercased()
                if !found.contains(token), packFile(token) != nil { packs.insert(token) }
            }
        }
        return found + packs.sorted()
    }

    // GeneralsX @feature iOS launcher 08/12/2026 (Ahmed Hasanen) Voice packs, tied to the game language.
    // The .big files of a language's voices (AudioEnglishZH / SpeechEnglishZH / EnglishZH / W3DEnglishZH
    // with that language's sounds, as voice-pack makers ship them) live in Languages/<lang>/ in the
    // game folder, or in Documents/Languages/<lang>/. Two folders down, so the game's own archive
    // search never loads them by itself; on Play the chosen language's folder is mounted over the
    // game's archives through mods_active.txt (ModStore), and the English files stay untouched.
    static func voiceFolder(_ token: String, dataFolder: URL?) -> URL? {
        let roots = [dataFolder.flatMap { find("Languages", in: $0) }, find("Languages", in: documentsDir)]
        for root in roots.compactMap({ $0 }) {
            guard let dir = find(token, in: root),
                  let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
                  files.contains(where: { $0.lowercased().hasSuffix(".big") }) else { continue }
            return dir
        }
        return nil
    }

    /// The voice folder chosen on the last Play (nil: the game's own voices).
    static private(set) var activeVoiceFolder: URL?

    /// Exports the choice for the engine (called on Play).
    static func apply(dataFolder: URL?) {
        var token = current
        if !available(dataFolder: dataFolder).contains(token) { token = "english" }
        setenv("GENERALSX_TEXT_LANGUAGE", token, 1)
        if let pack = packFile(token) {
            setenv("GENERALSX_TEXT_FILE", pack.path, 1)
        } else {
            unsetenv("GENERALSX_TEXT_FILE")
        }
        activeVoiceFolder = token == "english" ? nil : voiceFolder(token, dataFolder: dataFolder)
        FileHandle.standardError.write("INFO: launcher: text language \(token), voices \(activeVoiceFolder?.path ?? "game default")\n".data(using: .utf8)!)
    }
}

// MARK: - Community Patch 2

enum CommunityPatch {
    static let prefKey = "gx_community_patch_enabled"
    static let fileName = "500_900_CommunityPatch_CoreINI.big"

    /// The GeneralsOnline package's copy: downloaded when newer, otherwise the one in the IPA (OnlineData).
    static var bundled: URL? { OnlineData.activePatch }

    /// On by default, as in the GeneralsOnline PC client.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: prefKey) == nil ? true : UserDefaults.standard.bool(forKey: prefKey) }
        set { UserDefaults.standard.set(newValue, forKey: prefKey) }
    }

    static var userDataDir: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/GeneralsX/GeneralsZH", isDirectory: true)
    }

    /// Places or withdraws the archive for the engine (called on Play).
    static func apply() {
        let fm = FileManager.default
        let marker = userDataDir.appendingPathComponent("gx_no_community_patch.txt")
        let dir = userDataDir.appendingPathComponent("GeneralsOnlineGameData", isDirectory: true)
        let installed = dir.appendingPathComponent(fileName)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard enabled, let bundled else {
            try? "Community Patch switched off in the launcher.\n".write(to: marker, atomically: true, encoding: .utf8)
            return
        }
        try? fm.removeItem(at: marker)
        if !fm.contentsEqual(atPath: installed.path, andPath: bundled.path) {
            try? fm.removeItem(at: installed)
            try? fm.copyItem(at: bundled, to: installed)
        }
    }
}

// MARK: - GeneralsOnline account

@MainActor
final class OnlineAccount: ObservableObject {
    static let apiBase = "https://api.playgenerals.online/env/prod/contract/1/"
    static let apiBaseAlt = "https://api-ru.playgenerals.online/env/prod/contract/1/"
    static let loginPage = "https://www.playgenerals.online/login/?gamecode="
    static let clientId = "gen_online_30hz"

    @Published private(set) var displayName: String?
    @Published private(set) var signedIn = false
    @Published private(set) var busy = false
    @Published var message: String?

    private var loginCode: String?
    private var pollTask: Task<Void, Never>?

    /// Same folder as GX_IOSOnlineStorageDir() / GX_OnlineStorageDir() in the engine.
    static var markerFile: URL {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("generalsonline_session.txt")
    }

    init() { reload() }

    func reload() {
        let marker = Self.readMarker()
        signedIn = !(marker["session_token"] ?? "").isEmpty || !(marker["refresh_token"] ?? "").isEmpty
        let name = marker["display_name"] ?? ""
        displayName = name.isEmpty ? nil : name
    }

    // Identity of this install (NetworkDiagnostics.syntheticMac on Android).
    private static var installId: String {
        if let id = UserDefaults.standard.string(forKey: "gx_install_id"), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: "gx_install_id")
        return id
    }

    private static func digest(_ s: String) -> [UInt8] { Array(SHA256.hash(data: Data(s.utf8))) }

    private static var syntheticMac: String {
        let d = digest(installId + "|mac")
        return String(format: "%02X:%02X:%02X:%02X:%02X:%02X", (d[0] & 0xFE) | 0x02, d[1], d[2], d[3], d[4], d[5])
    }

    private static var volumeSerial: String {
        let d = digest(installId + "|vol")
        return String(format: "%02X%02X%02X%02X", d[0], d[1], d[2], d[3])
    }

    private static func identity() -> [String: Any] {
        ["machine_guid": installId, "mac_addr": syntheticMac, "vol_serial": volumeSerial, "exe_crc": 0, "ini_crc": 0]
    }

    static func readMarker() -> [String: String] {
        guard let text = try? String(contentsOf: markerFile, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            out[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return out
    }

    private static func str(_ json: [String: Any], _ key: String) -> String {
        if let s = json[key] as? String { return s }
        if let n = json[key] as? NSNumber { return n.stringValue }
        return ""
    }

    private static func writeMarker(_ json: [String: Any]) {
        var s = ""
        s += "session_token=\(str(json, "session_token"))\n"
        s += "user_id=\((json["user_id"] as? NSNumber)?.int64Value ?? -1)\n"
        s += "display_name=\(str(json, "display_name"))\n"
        s += "ws_uri=\(str(json, "ws_uri"))\n"
        s += "machine_guid=\(installId)\nmac_addr=\(syntheticMac)\nvol_serial=\(volumeSerial)\n"
        let refresh = str(json, "refresh_token")
        if !refresh.isEmpty { s += "refresh_token=\(refresh)\n" }
        try? s.write(to: markerFile, atomically: true, encoding: .utf8)
    }

    /// POST to the API, then to the alternate host on a network failure.
    private static func post(_ endpoint: String, body: [String: Any], bearer: String? = nil) async -> (Int, [String: Any]?) {
        for base in [apiBase, apiBaseAlt] {
            guard let url = URL(string: base + endpoint) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let bearer, !bearer.isEmpty { req.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { continue }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            return (status, json)
        }
        return (-1, nil)
    }

    /// GET LoginCode, open the website (sign in or create the account there), poll CheckLogin.
    func signIn() {
        guard !busy else { return }
        busy = true
        message = L("Contacting playgenerals.online…")
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            var code = ""
            if let url = URL(string: Self.apiBase + "LoginCode"),
               let (data, _) = try? await URLSession.shared.data(from: url),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (json["success"] as? Bool) == true {
                code = Self.str(json, "login_code")
            }
            guard !code.isEmpty, let page = URL(string: Self.loginPage + code) else {
                self.finish(L("Could not get a login code from the server."))
                return
            }
            self.message = L("Finish signing in (or create your account) in the browser, then come back here.")
            await UIApplication.shared.open(page)
            var body = Self.identity()
            body["code"] = code
            body["client_id"] = Self.clientId
            for _ in 0..<180 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                let (status, json) = await Self.post("CheckLogin", body: body)
                guard let json else { self.finish(L("Network error while signing in.")); return }
                if status == 423 {
                    let reason = Self.str(json, "ban_reason")
                    self.finish(L("This account is banned from GeneralsOnline.") + (reason.isEmpty ? "" : "\n" + reason))
                    return
                }
                if (json["result"] as? NSNumber)?.intValue == 1 {
                    Self.writeMarker(json)
                    let name = Self.str(json, "display_name")
                    self.finish(L("Welcome, %@!", name.isEmpty ? "Commander" : name))
                    return
                }
            }
            self.finish(L("Sign-in timed out. Tap Sign in / Sign up to try again."))
        }
    }

    private func finish(_ text: String?) {
        busy = false
        message = text
        reload()
    }

    func signOut() {
        pollTask?.cancel()
        busy = false
        message = nil
        try? FileManager.default.removeItem(at: Self.markerFile)
        reload()
    }

    /// Trades the cached refresh token for a fresh session (tokens expire after a few hours).
    func refreshSilently() {
        guard let refresh = Self.readMarker()["refresh_token"], !refresh.isEmpty else { return }
        Task { @MainActor in
            let (_, json) = await Self.post("LoginWithToken", body: Self.identity(), bearer: refresh)
            if let json, (json["result"] as? NSNumber)?.intValue == 1 {
                Self.writeMarker(json)
                self.reload()
            }
        }
    }

    func cancel() { pollTask?.cancel(); busy = false }
}

// MARK: - Views

/// Home > Language: one choice for the game text and this launcher.
struct LanguageSection: View {
    @ObservedObject var model: LauncherModel

    var body: some View {
        Section {
            Picker(selection: Binding(get: { model.gameLanguage }, set: { model.setGameLanguage($0) })) {
                ForEach(GameLanguage.available(dataFolder: model.activeDataFolder), id: \.self) { token in
                    Text(GameLanguage.displayName(token)).tag(token)
                }
            } label: {
                Label(L("Game and launcher language"), systemImage: "globe")
            }
        } header: {
            Text(L("Language"))
        } footer: {
            Text(L("Community translations are built into the app; official languages come from your own game files."))
        }
    }
}

/// Home > Community Patch 2.
struct CommunityPatchSection: View {
    @ObservedObject var model: LauncherModel

    var body: some View {
        if CommunityPatch.bundled != nil {
            Section {
                Toggle(isOn: Binding(get: { model.communityPatch }, set: { model.setCommunityPatch($0) })) {
                    SettingLabel(title: L("Use Community Patch 2 (recommended)"),
                                 detail: L("Bug fixes and balance improvements. GeneralsOnline players use the same patch, so keep it on for online play. Turn it off to play the original 1.04 data (for example with mods)."))
                }
            } header: {
                Text(L("Community Patch 2"))
            }
        }
        OnlineDataSection()
    }
}

/// GeneralsOnline game data: version in use, update state and a manual check (OnlineData.swift).
struct OnlineDataSection: View {
    @ObservedObject private var updater = OnlineDataUpdater.shared

    var body: some View {
        Section {
            LabeledContent(L("Version")) {
                Text(updater.version ?? L("Not installed yet."))
                    .font(.callout.monospaced())
            }
            HStack {
                Text(statusText).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                switch updater.state {
                case .checking, .downloading, .installing:
                    ProgressView()
                default:
                    Button(L("Check for updates")) { updater.check() }
                }
            }
        } header: {
            Text(L("Online game data"))
        } footer: {
            Text(L("The community patch and maps GeneralsOnline games are played with. Included in the app and updated automatically when GeneralsOnline publishes a new version."))
        }
    }

    private var statusText: String {
        switch updater.state {
        case .idle: return ""
        case .checking: return L("Checking for updates…")
        case .downloading(let percent): return L("Downloading… %@", "\(percent)%")
        case .installing: return L("Installing…")
        case .upToDate: return L("Up to date")
        case .updated(let version): return L("Updated to %@", version)
        case .failed(let reason): return L("Update failed: %@", reason)
        }
    }
}

/// Online: GeneralsOnline account.
struct OnlineView: View {
    @ObservedObject var account: OnlineAccount

    var body: some View {
        Form {
            Section {
                if account.signedIn {
                    Label(L("Signed in as %@", account.displayName ?? "Commander"), systemImage: "person.crop.circle.badge.checkmark")
                        .font(.headline)
                    Text(L("Open Multiplayer › Online in the game to play."))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L("Sign in or create a free account on playgenerals.online (Discord, Steam, GameReplays or e-mail) to play online."))
                }
                if let message = account.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if account.busy {
                    HStack(spacing: 12) {
                        ProgressView()
                        Button(L("Cancel"), role: .cancel) { account.cancel() }
                    }
                } else {
                    Button {
                        account.signIn()
                    } label: {
                        Label(L("Sign in / Sign up"), systemImage: "person.badge.key")
                    }
                    if account.signedIn {
                        Button(role: .destructive) {
                            account.signOut()
                        } label: {
                            Label(L("Sign out"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
            } header: {
                Text(L("GeneralsOnline multiplayer"))
            }
        }
        .navigationTitle(L("Online"))
        .onAppear { account.reload() }
    }
}

/// Help > About: developer credits.
struct AboutSection: View {
    static let developer = "Ahmed Hasanen"

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Developer: %@", Self.developer)).font(.headline)
                Text("© \(Self.developer)").foregroundStyle(.secondary)
            }
            Link(destination: URL(string: "https://t.me/hmdev")!) {
                Label("Telegram @hmdev", systemImage: "paperplane")
            }
            Link(destination: URL(string: "https://ipafire.com")!) {
                Label("ipafire.com — Fire Store", systemImage: "flame")
            }
        } header: {
            Text(L("Developer"))
        }
    }
}
#endif
