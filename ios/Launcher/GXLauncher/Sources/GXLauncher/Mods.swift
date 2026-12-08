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

// GeneralsX @feature iOS launcher 08/12/2026 (Ahmed Hasanen) Mods: the installed list (on/off, order,
// delete), Add file (.big / .zip from Files) and the download catalog. A catalog entry with a direct
// link downloads here; one with only a web page (ModDB) opens that page in an in-launcher browser,
// and the file the site hands over is caught and installed (ModWebDownloader). The catalog is a JSON
// file fetched from the project's repository, with the copy in the bundle as the fallback, so mods
// can be added to it without a new IPA.

#if canImport(UIKit) && os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import GXLauncherCore

// MARK: - Catalog

struct ModCatalogEntry: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let summary: [String: String]?
    let version: String?
    let size: String?
    /// A direct file link (.zip / .big): downloaded without a browser.
    let download: String?
    /// The mod's download page: opened in the in-launcher browser.
    let page: String?
    /// Offline only (the online lobby needs the same mod on every player).
    let offlineOnly: Bool?

    func localizedSummary(_ token: String) -> String {
        guard let summary else { return "" }
        return summary[token] ?? summary["english"] ?? summary.values.first ?? ""
    }
}

private struct ModCatalogFile: Codable {
    let mods: [ModCatalogEntry]
}

enum ModCatalog {
    static let remoteURL = URL(string: "https://raw.githubusercontent.com/lamassuiqnf/Generals-ZH-iOS/ios-go/ios/mods-catalog.json")!

    static func bundled() -> [ModCatalogEntry] {
        guard let url = Bundle.module.url(forResource: "mods-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(ModCatalogFile.self, from: data) else { return [] }
        return file.mods
    }

    static func fetch() async -> [ModCatalogEntry]? {
        var request = URLRequest(url: remoteURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("GeneralsZH-iOS", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let file = try? JSONDecoder().decode(ModCatalogFile.self, from: data) else { return nil }
        return file.mods
    }
}

// MARK: - Model

/// Read from the import thread, set from the screen.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

@MainActor
final class ModsModel: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var mods: [InstalledMod] = []
    @Published var catalog: [ModCatalogEntry] = ModCatalog.bundled()
    /// What is being downloaded or installed, and how far (0...1, nil = unknown).
    @Published var busyTitle: String?
    @Published var busyProgress: Double?
    @Published var message: String?
    @Published var webEntry: ModCatalogEntry?

    private let paths = LauncherPaths.current
    private var session: URLSession?
    private var directEntry: ModCatalogEntry?
    private let cancelFlag = CancelFlag()
    private var cancelled: Bool {
        get { cancelFlag.value }
        set { cancelFlag.value = newValue }
    }

    func refresh() {
        mods = ModStore.list(paths: paths)
    }

    func loadCatalog() async {
        if let remote = await ModCatalog.fetch(), !remote.isEmpty { catalog = remote }
    }

    func setEnabled(_ mod: InstalledMod, _ on: Bool) {
        guard let i = mods.firstIndex(where: { $0.name == mod.name }) else { return }
        mods[i].enabled = on
        ModStore.saveOrder(mods)
    }

    func move(from: IndexSet, to: Int) {
        mods.move(fromOffsets: from, toOffset: to)
        ModStore.saveOrder(mods)
    }

    func delete(at offsets: IndexSet) {
        for i in offsets {
            do { try ModStore.delete(mods[i]) } catch { message = L("Could not delete the mod: ") + error.localizedDescription }
        }
        refresh()
        ModStore.saveOrder(mods)
    }

    // MARK: Installing

    func install(_ file: URL, name: String?, scoped: Bool) {
        busyTitle = L("Installing…")
        busyProgress = 0
        cancelled = false
        let paths = self.paths
        let flag = cancelFlag
        Task.detached(priority: .userInitiated) { [weak self] in
            let access = scoped && file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            let result: Result<String, Error>
            do {
                let installed = try ModStore.importFile(file, suggestedName: name, paths: paths, progress: { value in
                    Task { @MainActor in self?.busyProgress = value }
                }, shouldContinue: { !flag.value })
                result = .success(installed)
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                guard let self else { return }
                self.busyTitle = nil
                self.busyProgress = nil
                switch result {
                case .success(let installed):
                    self.message = String(format: L("Installed \"%@\". It is switched on: tap Play to use it."), installed)
                case .failure(let error):
                    self.message = Self.describe(error)
                }
                self.refresh()
            }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error as? ModImportError {
        case .unsupportedFormat(let ext)?:
            return String(format: L("%@ files cannot be opened on iOS. Unpack it on a computer and send the folder as a .zip, or the .big files themselves."), ext)
        case .wholeGame?:
            return L("This is a complete copy of the game, not a mod. Put game data in the game folder instead.")
        case .noGameFiles?:
            return L("No game files found: a mod needs .big files or Data / Art / Window folders.")
        case .failed(let why)?:
            return L("The mod could not be installed: ") + why
        case nil:
            return L("The mod could not be installed: ") + error.localizedDescription
        }
    }

    func cancel() {
        cancelled = true
        session?.invalidateAndCancel()
        session = nil
        busyTitle = nil
        busyProgress = nil
    }

    // MARK: Direct downloads

    func download(_ entry: ModCatalogEntry) {
        if let link = entry.download, let url = URL(string: link) {
            directEntry = entry
            busyTitle = String(format: L("Downloading %@…"), entry.name)
            busyProgress = 0
            cancelled = false
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
            self.session = session
            session.downloadTask(with: url).resume()
        } else if entry.page != nil {
            webEntry = entry
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        let value = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil
        Task { @MainActor in self.busyProgress = value }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file is deleted when this returns: move it first.
        let name = downloadTask.response?.suggestedFilename ?? downloadTask.originalRequest?.url?.lastPathComponent ?? "mod.zip"
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + name)
        try? FileManager.default.moveItem(at: location, to: kept)
        Task { @MainActor in
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            let entryName = self.directEntry?.name
            self.install(kept, name: entryName, scoped: false)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            if !self.cancelled { self.message = L("The download failed: ") + error.localizedDescription }
            self.busyTitle = nil
            self.busyProgress = nil
            self.session = nil
        }
    }
}

// MARK: - Screen

struct ModsView: View {
    @StateObject private var model = ModsModel()
    @State private var importing = false

    private var languageToken: String { GameLanguage.current }

    var body: some View {
        Form {
            if let title = model.busyTitle {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.headline)
                        if let p = model.busyProgress {
                            ProgressView(value: p)
                            Text("\(Int(p * 100))%").font(.caption).foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                        }
                        Button(L("Cancel"), role: .cancel) { model.cancel() }
                    }
                }
            }

            installedSection
            addSection
            catalogSection
        }
        .navigationTitle(L("Mods"))
        .toolbar { EditButton() }
        .onAppear { model.refresh() }
        .task { await model.loadCatalog() }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [.zip, UTType(filenameExtension: "big") ?? .data, UTType(filenameExtension: "gib") ?? .data, .data],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.install(url, name: nil, scoped: true)
            }
        }
        .sheet(item: $model.webEntry) { entry in
            ModWebDownloadSheet(entry: entry) { file, suggested in
                model.webEntry = nil
                model.install(file, name: entry.name.isEmpty ? suggested : entry.name, scoped: false)
            }
        }
        .alert(L("Mods"), isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button(L("OK"), role: .cancel) { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }

    private var installedSection: some View {
        Section {
            if model.mods.isEmpty {
                Text(L("No mods installed yet. Add a file or download one below."))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.mods) { mod in
                Toggle(isOn: Binding(get: { mod.enabled }, set: { model.setEnabled(mod, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mod.name)
                        Text(String(format: L("%d archive(s) · %@"), mod.archiveCount,
                                    ByteCountFormatter.string(fromByteCount: Int64(mod.sizeBytes), countStyle: .file)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onMove(perform: model.move)
            .onDelete(perform: model.delete)
        } header: {
            Text(L("Installed"))
        } footer: {
            Text(L("Switched-on mods load when you tap Play; the top one wins where two change the same file. Drag to reorder with Edit, swipe to delete. Mods are kept in the Files app under On My iPhone > GeneralsXZH > mods. Online, a mod must match every other player's, so the Community Patch is turned off while a mod with game rules is on."))
        }
    }

    private var addSection: some View {
        Section {
            Button {
                importing = true
            } label: {
                Label(L("Add file (.zip or .big)"), systemImage: "plus.circle")
            }
            .disabled(model.busyTitle != nil)
        } footer: {
            Text(L("A mod or a patch for one: a .zip is unpacked into its own mod folder. RAR and 7z cannot be opened on iOS."))
        }
    }

    private var catalogSection: some View {
        Section {
            ForEach(model.catalog) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.name).font(.headline)
                        Spacer()
                        if let version = entry.version { Text(version).font(.caption).foregroundStyle(.secondary) }
                    }
                    let summary = entry.localizedSummary(languageToken)
                    if !summary.isEmpty { Text(summary).font(.footnote).foregroundStyle(.secondary) }
                    HStack {
                        if let size = entry.size { Text(size).font(.caption).foregroundStyle(.secondary) }
                        if entry.offlineOnly == true {
                            Text(L("Offline only")).font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        Button(entry.download != nil ? L("Download") : L("Open download page")) {
                            model.download(entry)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busyTitle != nil)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(L("Download mods"))
        } footer: {
            Text(L("Mods are made by their own authors and downloaded from their pages. On a download page, tap the site's download button: the file is installed here when it arrives. Large mods can take a while; keep the app open."))
        }
    }
}

// MARK: - In-launcher browser for download pages

struct ModWebDownloadSheet: View {
    let entry: ModCatalogEntry
    let onDownloaded: (URL, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = ModWebDownloadState()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let progress = state.progress {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(format: L("Downloading %@…"), state.fileName ?? entry.name)).font(.footnote)
                        ProgressView(value: progress)
                    }
                    .padding()
                }
                ModWebView(url: URL(string: entry.page ?? "about:blank")!, state: state) { file, name in
                    onDownloaded(file, name)
                }
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Close")) { state.cancel(); dismiss() }
                }
            }
        }
    }
}

@MainActor
final class ModWebDownloadState: NSObject, ObservableObject {
    @Published var progress: Double?
    @Published var fileName: String?
    var download: WKDownload?
    var observation: NSKeyValueObservation?

    func cancel() {
        download?.cancel { _ in }
        download = nil
        observation = nil
    }
}

struct ModWebView: UIViewRepresentable {
    let url: URL
    let state: ModWebDownloadState
    let onDownloaded: (URL, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        let parent: ModWebView
        private var destination: URL?
        private var suggested = "mod.zip"

        init(_ parent: ModWebView) { self.parent = parent }

        private static let archiveExtensions: Set<String> = ["zip", "big", "gib", "rar", "7z"]

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let disposition = (navigationResponse.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
            let ext = navigationResponse.response.url?.pathExtension.lowercased() ?? ""
            if !navigationResponse.canShowMIMEType || disposition.contains("attachment") || Self.archiveExtensions.contains(ext) {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
        }

        // Links that open a new window (mirror pages) load in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            start(download)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            start(download)
        }

        private func start(_ download: WKDownload) {
            download.delegate = self
            let state = parent.state
            Task { @MainActor in
                state.download = download
                state.progress = 0
                state.observation = download.progress.observe(\.fractionCompleted) { progress, _ in
                    let value = progress.fractionCompleted
                    Task { @MainActor in state.progress = value }
                }
            }
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            suggested = suggestedFilename
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(suggestedFilename)
            destination = file
            let state = parent.state
            Task { @MainActor in state.fileName = suggestedFilename }
            completionHandler(file)
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let destination else { return }
            let name = suggested
            let callback = parent.onDownloaded
            let state = parent.state
            Task { @MainActor in
                state.progress = nil
                state.observation = nil
                callback(destination, (name as NSString).deletingPathExtension)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            let state = parent.state
            Task { @MainActor in
                state.progress = nil
                state.observation = nil
            }
        }
    }
}
#endif
