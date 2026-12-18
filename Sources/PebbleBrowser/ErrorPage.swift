import Foundation
import WebKit

/// Pages shown when a site can't load or keeps crashing, in Pebble's colours.
@MainActor
enum ErrorPage {
    enum Kind {
        case offline, notFound, timeout, insecure, crashed, noHTTPS, other(String)

        init(_ error: NSError) {
            switch (error.domain, error.code) {
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
                self = .offline
            case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
                self = .notFound
            case (NSURLErrorDomain, NSURLErrorTimedOut): self = .timeout
            case (NSURLErrorDomain, NSURLErrorSecureConnectionFailed),
                 (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
                 (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate),
                 (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot),
                 (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid),
                 (NSURLErrorDomain, NSURLErrorClientCertificateRejected):
                self = .insecure
            default: self = .other(error.localizedDescription)
            }
        }
    }

    static func show(in webView: WKWebView, url: URL, kind: Kind) {
        let host = url.host() ?? url.absoluteString
        let (icon, title, text): (String, String, String)
        switch kind {
        case .offline: (icon, title, text) = ("📡", "You're offline", "Check your Wi-Fi or network connection, then try again.")
        case .notFound: (icon, title, text) = ("🔍", "Can't find \(host)", "Check the address for typos. The site may also be down.")
        case .timeout: (icon, title, text) = ("⏳", "\(host) took too long to respond", "The site may be busy. Try again in a moment.")
        case .insecure: (icon, title, text) = ("🔒", "Secure connection failed", "Pebble couldn't confirm \(host) is who it says it is, so it didn't load the page.")
        case .crashed: (icon, title, text) = ("💥", "This page keeps crashing", "Pebble stopped reloading it. Try again, or the site may have a problem.")
        case .noHTTPS: (icon, title, text) = ("🔓", "\(host) doesn't support a secure connection",
                                             "Anything you send or see on this site could be read or changed by others on your network.")
        case .other(let message): (icon, title, text) = ("⚠️", "\(host) can't be reached", message)
        }
        let button: String
        if case .noHTTPS = kind {
            // Allowing http goes through Pebble so HTTPS-only lets this one site through.
            button = "<button onclick=\"webkit.messageHandlers.pebble.postMessage({t:'allowhttp',u:\(jsString(url.absoluteString))})\">Continue to Site</button>"
        } else {
            button = "<button onclick=\"location.href=\(jsString(url.absoluteString))\">Try Again</button>"
        }
        let s = SettingsStore.shared.settings
        let light = s.palette(dark: false), dark = s.palette(dark: true)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <meta name="color-scheme" content="light dark"><style>
        :root{--bg:\(light.raised);--fg:\(light.fg);--muted:\(Hex.mix(light.fg, light.raised, 0.4));--accent:\(light.accent);--field:\(light.field)}
        @media (prefers-color-scheme:dark){:root{--bg:\(dark.raised);--fg:\(dark.fg);--muted:\(Hex.mix(dark.fg, dark.raised, 0.4));--accent:\(dark.accent);--field:\(dark.field)}}
        html,body{height:100%;margin:0;background:var(--bg);color:var(--fg);font:15px -apple-system,system-ui,sans-serif}
        main{max-width:520px;margin:0 auto;padding:18vh 32px 0}
        .i{font-size:44px;margin-bottom:18px}
        h1{font-size:24px;font-weight:600;margin:0 0 10px}
        p{color:var(--muted);line-height:1.5;margin:0 0 6px}
        code{background:var(--field);border-radius:6px;padding:2px 6px;font-size:13px;word-break:break-all}
        button{margin-top:26px;background:var(--accent);color:#fff;border:0;border-radius:9px;padding:10px 20px;font:inherit;font-weight:600;cursor:pointer}
        button:hover{filter:brightness(1.08)}
        </style></head><body><main>
        <div class="i">\(icon)</div><h1>\(escape(title))</h1><p>\(escape(text))</p>
        <p><code>\(escape(url.absoluteString))</code></p>
        \(button)
        </main></body></html>
        """
        webView.loadHTMLString(html, baseURL: url)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        let json = String(decoding: data, as: UTF8.self)
        return escape(String(json.dropFirst().dropLast()))
    }
}
