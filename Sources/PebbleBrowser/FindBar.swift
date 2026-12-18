import AppKit
import WebKit

/// Find in page (Cmd-F). Enter or Cmd-G for next, Shift-Enter or Cmd-Shift-G for previous, Esc to close.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate {
    var webView: () -> WKWebView? = { nil }
    var onClose: (() -> Void)?
    let field = NSSearchField()
    private let status = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.placeholderString = "Find in page"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(search)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)

        wantsLayer = true
        let previous = button("chevron.up", "Previous (⇧⌘G)", #selector(findPrevious))
        let next = button("chevron.down", "Next (⌘G)", #selector(findNext))
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.bezelStyle = .push
        done.controlSize = .small

        let stack = NSStackView(views: [field, status, previous, next, done])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focus() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    @objc func findNext() { find(backwards: false) }
    @objc func findPrevious() { find(backwards: true) }
    @objc private func search() { find(backwards: false) }

    @objc func close() {
        webView()?.evaluateJavaScript("window.getSelection().removeAllRanges()")
        onClose?()
    }

    private func find(backwards: Bool) {
        let text = field.stringValue
        guard !text.isEmpty, let webView = webView() else { status.stringValue = ""; return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        config.caseSensitive = false
        webView.find(text, configuration: config) { [weak self] result in
            self?.status.stringValue = result.matchFound ? "" : "Not found"
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        case #selector(NSResponder.insertNewline(_:)):
            find(backwards: NSEvent.modifierFlags.contains(.shift)); return true
        default: return false
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let b = ToolbarButton(symbol: symbol, label: label, side: 26)
        b.target = self
        b.action = action
        return b
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Palette.toolbar.cgColor }
}
