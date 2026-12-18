import AppKit
import SwiftUI
import WebKit

extension Notification.Name {
    static let downloadsChanged = Notification.Name("PebbleDownloadsChanged")
}

/// Saves downloads to ~/Downloads (never overwriting a file) and tracks them for the
/// toolbar's downloads button and panel.
@MainActor
final class Downloads: NSObject, ObservableObject, WKDownloadDelegate {
    static let shared = Downloads()

    @MainActor
    final class Item: ObservableObject, Identifiable {
        enum State { case running, done, failed, cancelled }
        let id = UUID()
        let download: WKDownload
        @Published var name: String
        @Published var file: URL?
        @Published var fraction: Double = 0
        @Published var received: Int64 = 0
        @Published var total: Int64 = 0
        @Published var state: State = .running
        var observer: NSKeyValueObservation?

        init(_ download: WKDownload) {
            self.download = download
            name = download.originalRequest?.url?.lastPathComponent ?? "Download"
        }
    }

    /// Newest first. Kept for this session only.
    @Published private(set) var items: [Item] = []
    var activeCount: Int { items.filter { $0.state == .running }.count }

    func track(_ download: WKDownload) {
        download.delegate = self
        let item = Item(download)
        item.observer = download.progress.observe(\.fractionCompleted) { [weak item] p, _ in
            let fraction = p.fractionCompleted, done = p.completedUnitCount, total = p.totalUnitCount
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    item?.fraction = fraction
                    item?.received = done
                    if total > 0 { item?.total = total }
                }
            }
        }
        items.insert(item, at: 0)
        changed()
    }

    private func item(for download: WKDownload) -> Item? { items.first { $0.download === download } }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = (suggestedFilename as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var target = folder.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            n += 1
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
        }
        if let item = item(for: download) {
            item.name = target.lastPathComponent
            item.file = target
            if response.expectedContentLength > 0 { item.total = response.expectedContentLength }
        }
        changed()
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let item = item(for: download) {
            item.state = .done
            item.fraction = 1
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: item.file?.path)
            // Bounce the Dock icon once if you're in another app.
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
        changed()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let item = item(for: download), item.state == .running { item.state = .failed }
        NSLog("PebbleBrowser: download failed: \(error.localizedDescription)")
        changed()
    }

    func cancel(_ item: Item) {
        item.state = .cancelled
        item.download.cancel { _ in }
        if let file = item.file { try? FileManager.default.removeItem(at: file) }
        changed()
    }

    func clearFinished() {
        items.removeAll { $0.state != .running }
        changed()
    }

    private func changed() {
        let active = activeCount
        NSApp.dockTile.badgeLabel = active > 0 ? "\(active)" : nil
        NotificationCenter.default.post(name: .downloadsChanged, object: nil)
    }
}

// MARK: - Panel

/// The popover under the toolbar's downloads button.
struct DownloadsPanel: View {
    @ObservedObject private var downloads = Downloads.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Clear") { downloads.clearFinished() }
                    .buttonStyle(.borderless)
                    .disabled(downloads.items.allSatisfy { $0.state == .running })
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            if downloads.items.isEmpty {
                Text("No downloads yet.").foregroundStyle(.secondary).padding(16)
            } else {
                ScrollView {
                    VStack(spacing: 2) { ForEach(downloads.items) { DownloadRow(item: $0) } }
                        .padding(.horizontal, 8)
                }
                .frame(maxHeight: 320)
            }
            Divider().padding(.top, 6)
            Button {
                NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
            } label: {
                Label("Open Downloads Folder", systemImage: "folder")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 360)
    }
}

private struct DownloadRow: View {
    @ObservedObject var item: Downloads.Item
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                switch item.state {
                case .running:
                    ProgressView(value: item.fraction).controlSize(.small)
                    Text(sizeText).font(.caption).foregroundStyle(.secondary)
                case .done:
                    Text(ByteCountFormatter.string(fromByteCount: max(item.received, item.total), countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                case .failed: Text("Failed").font(.caption).foregroundStyle(.red)
                case .cancelled: Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            if item.state == .running {
                Button { Downloads.shared.cancel(item) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Cancel")
            } else if item.state == .done, let file = item.file {
                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Show in Finder")
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Color.primary.opacity(0.07) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if item.state == .done, let file = item.file { NSWorkspace.shared.open(file) } }
        .help(item.state == .done ? "Double-click to open" : "")
    }

    private var icon: NSImage {
        if let file = item.file, item.state == .done, FileManager.default.fileExists(atPath: file.path) {
            return NSWorkspace.shared.icon(forFile: file.path)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    private var sizeText: String {
        let got = ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file)
        guard item.total > 0 else { return got }
        return "\(got) of \(ByteCountFormatter.string(fromByteCount: item.total, countStyle: .file))"
    }
}
