import AppKit

// Used by scripts/build-app.sh to make the app icon: PebbleBrowser --write-iconset <folder>
if let i = CommandLine.arguments.firstIndex(of: "--write-iconset"), i + 1 < CommandLine.arguments.count {
    do { try AppIcon.writeIconset(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
