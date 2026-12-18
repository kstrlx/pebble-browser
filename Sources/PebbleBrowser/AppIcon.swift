import AppKit

/// Pebble's icon: a white pebble on a rounded square in the accent colour.
/// Drawn in code so the Dock icon can follow the accent setting.
enum AppIcon {
    static func image(accent: NSColor, side: CGFloat = 1024) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let s = rect.width / 1024
            // Standard macOS icon grid: an 824-pt rounded square centred in 1024.
            let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
            let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
            shadow.shadowBlurRadius = 24 * s
            shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
            shadow.set()
            accent.setFill()
            tilePath.fill()
            NSGraphicsContext.restoreGraphicsState()

            let base = accent.usingColorSpace(.sRGB) ?? accent
            let top = base.blended(withFraction: 0.28, of: .white) ?? base
            let bottom = base.blended(withFraction: 0.22, of: .black) ?? base
            NSGradient(starting: top, ending: bottom)?.draw(in: tilePath, angle: -90)

            // The pebble: a soft, slightly tilted oval with a shadow under it.
            let pebbleRect = NSRect(x: 250 * s, y: 330 * s, width: 524 * s, height: 384 * s)
            let pebble = NSBezierPath(ovalIn: pebbleRect)
            var turn = AffineTransform(translationByX: 512 * s, byY: 522 * s)
            turn.rotate(byDegrees: -14)
            turn.translate(x: -512 * s, y: -522 * s)
            pebble.transform(using: turn)

            NSGraphicsContext.saveGraphicsState()
            let drop = NSShadow()
            drop.shadowColor = NSColor.black.withAlphaComponent(0.25)
            drop.shadowBlurRadius = 30 * s
            drop.shadowOffset = NSSize(width: 0, height: -22 * s)
            drop.set()
            NSColor.white.setFill()
            pebble.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.88, alpha: 1))?.draw(in: pebble, angle: -80)
            return true
        }
    }

    /// Writes an .iconset folder (for `iconutil`) with every size macOS wants.
    static func writeIconset(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let accent = Hex.color(Settings.themes[0].light.accent)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = size * scale
                let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                image(accent: accent, side: CGFloat(px)).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
                NSGraphicsContext.restoreGraphicsState()
                try rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
            }
        }
    }

    /// Sets the Dock icon to the current accent colour.
    @MainActor
    static func applyToDock() {
        let palette = SettingsStore.shared.settings.palette(dark: false)
        NSApp.applicationIconImage = image(accent: Hex.color(palette.accent), side: 512)
    }
}
