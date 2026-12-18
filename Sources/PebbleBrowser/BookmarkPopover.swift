import SwiftUI

/// The star's popover: rename the bookmark or remove it, like Chrome's.
struct BookmarkPopover: View {
    let url: URL
    let isNew: Bool
    let close: () -> Void
    @ObservedObject private var bookmarks = Bookmarks.shared
    @State private var name = ""

    init(url: URL, isNew: Bool, close: @escaping () -> Void) {
        self.url = url
        self.isNew = isNew
        self.close = close
        _name = State(initialValue: Bookmarks.shared.items.first { $0.url == url.absoluteString }?.title ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Bookmark added" : "Edit bookmark").font(.headline)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
            Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            HStack {
                Button("Remove") {
                    bookmarks.items.removeAll { $0.url == url.absoluteString }
                    close()
                }
                Spacer()
                Button("Done", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let i = bookmarks.items.firstIndex(where: { $0.url == url.absoluteString }), !trimmed.isEmpty {
            bookmarks.items[i].title = trimmed
        }
        close()
    }
}
