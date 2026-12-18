import Foundation
import WebKit

/// Your own CSS and userscripts, read from ~/Library/Application Support/PebbleBrowser:
/// - user.css: added to every page
/// - UserScripts/*.js: Tampermonkey-style scripts. Honors @match, @include, @exclude, @run-at
///   and @noframes. Provides GM_addStyle, GM_getValue, GM_setValue, GM_deleteValue, GM_info and
///   unsafeWindow. Not provided: GM_xmlhttpRequest and other cross-site APIs.
enum UserScripts {
    /// Pebble's own helper in every frame. Tells the browser which link is under the mouse
    /// (for the link preview) and whether media is playing (for the tab's speaker icon),
    /// and lets the browser mute the frame. Messages go to the "pebble" handler.
    static let pageHelper = """
    (function(){
    if(window.__pebble)return;window.__pebble=1;
    var h=window.webkit&&webkit.messageHandlers&&webkit.messageHandlers.pebble;if(!h)return;
    var id=Math.random().toString(36).slice(2),playing=false;
    if(window===window.top){var last='';
      document.addEventListener('mouseover',function(e){
        var a=e.target&&e.target.closest?e.target.closest('a[href]'):null,u=a?a.href:'';
        if(u.indexOf('javascript:')===0)u='';
        if(u!==last){last=u;h.postMessage({t:'link',u:u});}
      },true);
      document.addEventListener('mouseleave',function(){if(last){last='';h.postMessage({t:'link',u:''});}});
    }
    function check(){
      var p=false;
      document.querySelectorAll('video,audio').forEach(function(m){
        if(!m.paused&&!m.ended&&m.volume>0&&(!m.muted||window.__pebbleMuted))p=true;});
      if(p!==playing){playing=p;h.postMessage({t:'media',p:p,f:id});}
    }
    ['play','playing','pause','ended','volumechange','emptied'].forEach(function(n){document.addEventListener(n,check,true);});
    document.addEventListener('play',function(e){if(window.__pebbleMuted&&e.target)e.target.muted=true;},true);
    window.__pebbleMute=function(m){window.__pebbleMuted=m;
      document.querySelectorAll('video,audio').forEach(function(x){x.muted=m;});check();};
    })();
    """

    static func install(into controller: WKUserContentController) {
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: pageHelper, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        let cssFile = Settings.dir.appendingPathComponent("user.css")
        if let css = try? String(contentsOf: cssFile, encoding: .utf8), !css.isEmpty {
            let source = """
            (function(){var s=document.createElement('style');s.textContent=\(json(css));
            (document.head||document.documentElement).appendChild(s);})();
            """
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        }

        let folder = Settings.dir.appendingPathComponent("UserScripts")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "js" {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let meta = metadata(source)
            let name = meta["name"]?.first ?? file.deletingPathExtension().lastPathComponent
            var includes = (meta["match"] ?? []) + (meta["include"] ?? [])
            if includes.isEmpty { includes = ["*"] }
            let excludes = (meta["exclude"] ?? []) + (meta["exclude-match"] ?? [])
            let runAt: WKUserScriptInjectionTime = meta["run-at"]?.first == "document-start" ? .atDocumentStart : .atDocumentEnd

            let wrapped = """
            (function(){
            var u=location.href;
            var inc=\(json(includes.map(regex))).map(function(r){return new RegExp(r)});
            var exc=\(json(excludes.map(regex))).map(function(r){return new RegExp(r)});
            if(!inc.some(function(r){return r.test(u)})||exc.some(function(r){return r.test(u)}))return;
            var NS='pebble-us:'+\(json(name))+':';
            var GM_info={script:{name:\(json(name))},scriptHandler:'Pebble'};
            var unsafeWindow=window;
            function GM_addStyle(c){var s=document.createElement('style');s.textContent=c;(document.head||document.documentElement).appendChild(s);return s}
            function GM_getValue(k,d){try{var v=localStorage.getItem(NS+k);return v===null?d:JSON.parse(v)}catch(e){return d}}
            function GM_setValue(k,v){try{localStorage.setItem(NS+k,JSON.stringify(v))}catch(e){}}
            function GM_deleteValue(k){try{localStorage.removeItem(NS+k)}catch(e){}}
            try{
            \(source)
            }catch(e){console.error('[Pebble userscript '+\(json(name))+']',e)}
            })();
            """
            controller.addUserScript(WKUserScript(source: wrapped, injectionTime: runAt,
                                                  forMainFrameOnly: meta["noframes"] != nil))
        }
    }

    /// Parses the // ==UserScript== header into key -> values.
    private static func metadata(_ source: String) -> [String: [String]] {
        guard let start = source.range(of: "==UserScript=="), let end = source.range(of: "==/UserScript==") else { return [:] }
        var meta: [String: [String]] = [:]
        for line in source[start.upperBound..<end.lowerBound].split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("//") else { continue }
            let body = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@") else { continue }
            let parts = body.dropFirst().split(separator: " ", maxSplits: 1)
            guard let key = parts.first else { continue }
            meta[String(key), default: []].append(parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
        }
        return meta
    }

    /// Turns a @match / @include pattern into a JS regex source.
    private static func regex(_ pattern: String) -> String {
        if pattern == "*" || pattern == "<all_urls>" { return "^(https?|file)://" }
        if pattern.hasPrefix("/"), pattern.hasSuffix("/"), pattern.count > 2 { return String(pattern.dropFirst().dropLast()) }
        var p = NSRegularExpression.escapedPattern(for: pattern)
        p = p.replacingOccurrences(of: "://\\*\\.", with: "://(?:[^/]*\\.)?")
        p = p.replacingOccurrences(of: "\\*", with: ".*")
        return "^" + p + "$"
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        (try? String(data: JSONEncoder().encode(value), encoding: .utf8)) ?? "null"
    }
}
