import QuickLook
import SwiftUI
import WebKit

// Browse extras: dark mode for every site, page translation, and downloads.

// MARK: - Dark mode

extension WebBlocker {
    /// Turns light pages dark (sites with their own dark theme already get it, because the page
    /// is told the phone is in dark mode). Pictures and videos are flipped back so they look right.
    static func darkModeScript(off: [String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: off)) ?? Data("[]".utf8)
        let list = String(decoding: data, as: UTF8.self)
        return """
        (() => {
          if (window.__velaDarkInstalled) return;
          window.__velaDarkInstalled = true;
          const off = \(list);
          const host = location.hostname.replace(/^www\\./, '');
          if (off.some(s => host === s || host.endsWith('.' + s))) return;
          const lum = (c) => {
            const m = (c || '').match(/rgba?\\(([^)]+)\\)/);
            if (!m) return null;
            const p = m[1].split(',').map(parseFloat);
            if (p.length > 3 && p[3] < 0.1) return null;
            return (0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]) / 255;
          };
          let applied = false;
          const apply = () => {
            if (applied) return;
            applied = true;
            const style = document.createElement('style');
            style.id = 'vela-dark';
            style.textContent = 'html{filter:invert(0.9) hue-rotate(180deg)!important;background:#fff!important}'
              + 'img,video,picture,canvas,iframe,embed,object,svg image,[style*="background-image"]{filter:invert(1) hue-rotate(180deg)!important}'
              + 'picture img{filter:none!important}';
            document.documentElement.appendChild(style);
          };
          const check = () => {
            if (applied || !document.body) return;
            let l = lum(getComputedStyle(document.body).backgroundColor);
            if (l === null) l = lum(getComputedStyle(document.documentElement).backgroundColor);
            if (l === null) l = 1;
            if (l > 0.55) apply();
          };
          check();
          setTimeout(check, 500);
          setTimeout(check, 1500);
        })();
        """
    }
}

extension BrowseModel {
    var darkModeOn: Bool { UserDefaults.standard.object(forKey: "browseDark") as? Bool ?? true }
    var darkOffSites: [String] { UserDefaults.standard.stringArray(forKey: "browseDarkOff") ?? [] }

    var darkOnCurrentSite: Bool {
        guard darkModeOn, let site = currentSite else { return darkModeOn }
        return !darkOffSites.contains { site == $0 || site.hasSuffix("." + $0) }
    }

    func toggleDarkOnCurrentSite() {
        guard let site = currentSite else { return }
        var list = darkOffSites
        if darkOnCurrentSite {
            list.append(site)
            flash("Dark mode off for \(site)")
        } else {
            list.removeAll { site == $0 || site.hasSuffix("." + $0) }
            flash("Dark mode on for \(site)")
        }
        UserDefaults.standard.set(list, forKey: "browseDarkOff")
        refreshScripts()
        webView?.reload()
        objectWillChange.send()
    }

    func setDarkMode(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "browseDark")
        refreshScripts()
        if !showStart { webView?.reload() }
    }

    // MARK: Translate

    /// The page is showing through Google's translation proxy.
    var isTranslated: Bool { url?.host?.hasSuffix(".translate.goog") ?? false }

    /// Opens the page translated into English (through Google Translate), or back to the original.
    func toggleTranslate() {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host else { return }
        if isTranslated {
            let encoded = String(host.dropLast(".translate.goog".count))
            parts.host = encoded.replacingOccurrences(of: "--", with: "\u{1}")
                .replacingOccurrences(of: "-", with: ".")
                .replacingOccurrences(of: "\u{1}", with: "-")
            parts.queryItems = parts.queryItems?.filter { !$0.name.hasPrefix("_x_tr_") }
            if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        } else {
            parts.host = host.replacingOccurrences(of: "-", with: "--").replacingOccurrences(of: ".", with: "-") + ".translate.goog"
            var items = parts.queryItems ?? []
            items += [URLQueryItem(name: "_x_tr_sl", value: "auto"), URLQueryItem(name: "_x_tr_tl", value: "en"),
                      URLQueryItem(name: "_x_tr_hl", value: "en"), URLQueryItem(name: "_x_tr_pto", value: "wapp")]
            parts.queryItems = items
        }
        parts.scheme = "https"
        if let target = parts.url {
            webView?.load(URLRequest(url: target))
            flash(isTranslated ? "Showing the original" : "Translating…")
        }
    }

    // MARK: Downloads

    static var downloadsFolder: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Saves the video playing on the page, when it's a plain file (streamed videos can't be saved).
    func saveVideo() {
        let script = """
        (() => {
          const videos = [...document.querySelectorAll('video')];
          const v = videos.find(v => !v.paused) || videos[0];
          if (!v) return '';
          return v.currentSrc || v.src || (v.querySelector('source') || {}).src || '';
        })()
        """
        webView?.evaluateJavaScript(script) { [weak self] result, _ in
            Task { @MainActor in
                guard let self else { return }
                let source = result as? String ?? ""
                guard let url = URL(string: source), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    self.flash(source.isEmpty ? "No video on this page" : "This video streams in pieces and can't be saved")
                    return
                }
                self.startDownload(url)
            }
        }
    }

    func startDownload(_ url: URL) {
        webView?.startDownload(using: URLRequest(url: url)) { [weak self] download in
            Task { @MainActor in self?.track(download) }
        }
    }

    func track(_ download: WKDownload) {
        download.delegate = self
        let item = DownloadItem(name: download.originalRequest?.url?.lastPathComponent ?? "Download")
        downloads.insert(item, at: 0)
        downloadIDs[ObjectIdentifier(download)] = item.id
        let observer = download.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in self?.updateDownload(item.id) { $0.progress = value } }
        }
        progressObservers[item.id] = observer
        flash("Downloading…")
    }

    func updateDownload(_ id: UUID, _ change: (inout DownloadItem) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[index])
    }

    /// Files already in Downloads (from earlier visits), newest first.
    func loadSavedDownloads() {
        let folder = Self.downloadsFolder
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                                 options: [.skipsHiddenFiles])) ?? []
        let active = downloads.filter { !$0.finished }
        let saved: [DownloadItem] = urls.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            var item = DownloadItem(name: url.lastPathComponent)
            item.file = url
            item.finished = true
            item.progress = 1
            item.size = Int64(values?.fileSize ?? 0)
            item.date = values?.contentModificationDate ?? Date()
            return item
        }
        downloads = active + saved.sorted { $0.date > $1.date }
    }

    func deleteDownload(_ item: DownloadItem) {
        if let file = item.file { try? FileManager.default.removeItem(at: file) }
        downloads.removeAll { $0.id == item.id }
    }
}

struct DownloadItem: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var progress: Double = 0
    var finished = false
    var failed = false
    var file: URL?
    var size: Int64 = 0
    var date = Date()
}

extension BrowseModel: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = Self.downloadsFolder
        let name = suggestedFilename.isEmpty ? "Download" : suggestedFilename
        var destination = folder.appendingPathComponent(name)
        let base = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        if let id = downloadIDs[ObjectIdentifier(download)] {
            let final = destination
            updateDownload(id) {
                $0.name = final.lastPathComponent
                $0.file = final
            }
        }
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let id = downloadIDs[ObjectIdentifier(download)] else { return }
        updateDownload(id) {
            $0.finished = true
            $0.progress = 1
            if let file = $0.file {
                $0.size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        progressObservers[id] = nil
        flash("Download finished")
        Haptics.tap()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let id = downloadIDs[ObjectIdentifier(download)] else { return }
        updateDownload(id) { $0.failed = true }
        progressObservers[id] = nil
        flash("Download failed")
    }
}

// MARK: - Downloads list

struct DownloadsView: View {
    @ObservedObject var model: BrowseModel
    @Environment(\.dismiss) private var dismiss
    @State private var preview: URL?

    var body: some View {
        NavigationStack {
            List {
                if model.downloads.isEmpty {
                    Text("Nothing downloaded yet. Files from websites, and videos saved from the \u{2022}\u{2022}\u{2022} menu, land here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.downloads) { item in
                    row(item)
                        .swipeActions {
                            Button(role: .destructive) { model.deleteDownload(item) } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .quickLookPreview($preview)
            .safeAreaInset(edge: .bottom) {
                Text("Saved in Files › On My iPhone › Vela › Downloads. Songs you download also show up in Listen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .onAppear { model.loadSavedDownloads() }
        .preferredColorScheme(.dark)
    }

    private func row(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(for: item.name))
                .font(.title3)
                .foregroundStyle(Color.browseAccent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).lineLimit(1)
                if item.failed {
                    Text("Failed").font(.caption).foregroundStyle(.red)
                } else if !item.finished {
                    ProgressView(value: item.progress).tint(Color.browseAccent)
                } else {
                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if item.finished, let file = item.file {
                ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if item.finished, let file = item.file { preview = file }
        }
    }

    private func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "webm": return "film"
        case "mp3", "m4a", "wav", "aac", "flac": return "music.note"
        case "jpg", "jpeg", "png", "gif", "heic", "webp": return "photo"
        case "pdf": return "doc.richtext"
        case "zip": return "doc.zipper"
        default: return "doc"
        }
    }
}
