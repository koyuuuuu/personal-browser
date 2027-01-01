import SwiftUI
import UniformTypeIdentifiers

/// The system supplies the selected item after the user presses Paste.
/// Accept both links shared as URLs and plain text copied from another app.
@MainActor
struct LinkPasteButton: View {
    let onPaste: (URL?) -> Void

    var body: some View {
        PasteButton(supportedContentTypes: [.url, .plainText]) { providers in
            guard let item = providers.first else { onPaste(nil); return }
            if item.canLoadObject(ofClass: NSURL.self) {
                item.loadObject(ofClass: NSURL.self) { value, _ in
                    let url = value as? URL
                    DispatchQueue.main.async {
                        if let url, WebURLPolicy.allows(url) { onPaste(url) }
                        else { loadText(item) }
                    }
                }
            } else {
                loadText(item)
            }
        }
    }

    private func loadText(_ item: NSItemProvider) {
        item.loadObject(ofClass: NSString.self) { value, _ in
            let url = (value as? String).flatMap(WatchHTML.pastedLink)
            DispatchQueue.main.async { onPaste(url) }
        }
    }
}
