import AppKit
import WebKit

/// Saves downloads to ~/Downloads, never overwriting an existing file.
@MainActor
final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()
    private var active: Set<WKDownload> = []

    func track(_ download: WKDownload) {
        download.delegate = self
        active.insert(download)
    }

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
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        active.remove(download)
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"),
                                                     object: download.progress.fileURL?.path)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        active.remove(download)
        NSLog("PebbleBrowser: download failed: \(error.localizedDescription)")
    }
}
