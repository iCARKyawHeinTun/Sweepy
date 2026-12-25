import AppKit
import SwiftUI
import WebKit

/// Shows a conversation: a header per email, and the chosen email's body.
struct ThreadReader: View {
    @EnvironmentObject var model: AppModel
    let thread: ThreadSummary
    @Binding var messages: [MessageDetail]
    var includeTrash = false
    /// Nil hides Block (for example in Deleting soon, where the sender is already blocked).
    var onBlock: (() -> Void)?
    var onReply: (MessageDetail) -> Void
    var onClose: () -> Void = {}
    /// Your labels on this conversation, shown under the subject.
    var labels: [UserLabel] = []
    var onRemoveLabel: ((String) -> Void)?
    /// Show only this email of the conversation (Deleting soon acts on single emails).
    var onlyMessageID: String? = nil

    @State private var shownID: String?
    @State private var loadImages = false
    @State private var error: String?
    @State private var loading = true
    @State private var hoveredLink: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.title2.weight(.bold))
                    .textSelection(.enabled)
                Spacer(minLength: 12)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close this email (Esc)")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, labels.isEmpty ? 10 : 6)

            if !labels.isEmpty {
                HStack(spacing: 6) {
                    ForEach(labels) { label in
                        LabelTag(label: label, large: true,
                                 onRemove: onRemoveLabel.map { remove in { remove(label.id) } })
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }

            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").padding()
                Spacer()
            } else {
                if messages.count > 1 {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(messages) { message in
                                Button { shownID = message.id; loadImages = false } label: {
                                    header(message, compact: true)
                                }
                                .buttonStyle(.plain)
                                .background(message.id == shownID ? Color.accentColor.opacity(0.12) : .clear)
                                Divider()
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                    Divider()
                }
                if let message = messages.first(where: { $0.id == shownID }) ?? messages.last {
                    header(message, compact: false)
                    let remembered = model.shouldLoadImages(from: message.fromAddress)
                    let showImages = loadImages || remembered
                    if MIME.hasRemoteImages(message) {
                        imageBar(message, showing: showImages, remembered: remembered)
                    }
                    MailWebView(html: MIME.readerHTML(for: message, loadRemoteImages: showImages),
                                alwaysLight: message.html != nil,
                                onHoverLink: { hoveredLink = $0 })
                        .overlay(alignment: .bottomLeading) {
                            if let hoveredLink { linkBar(hoveredLink) }
                        }
                }
            }
        }
        .task {
            do {
                let all = try await model.gmail.messages(inThread: thread.id, version: thread.version, includeTrash: includeTrash)
                messages = onlyMessageID.map { id in all.filter { $0.id == id } } ?? all
                if messages.isEmpty { throw ReaderError.gone }
                shownID = messages.last?.id
                error = nil
            } catch where error.isCancellation {
                return // the email was closed while loading
            } catch {
                messages = []
                self.error = AppModel.describe(error)
            }
            loading = false
        }
    }

    /// The address of the link under the pointer, like the status bar in Safari.
    private func linkBar(_ link: String) -> some View {
        let shown = link.lowercased().hasPrefix("mailto:") ? String(link.dropFirst(7)) : link
        return Text(shown)
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(white: 0.2).opacity(0.92), in: RoundedRectangle(cornerRadius: 5))
            .padding(6)
            .frame(maxWidth: 600, alignment: .leading)
            .allowsHitTesting(false)
    }

    /// "Load images" choices, or a note that images load automatically for this sender.
    @ViewBuilder
    private func imageBar(_ message: MessageDetail, showing: Bool, remembered: Bool) -> some View {
        if !showing {
            HStack {
                Image(systemName: "photo.badge.exclamationmark")
                Text("External images are blocked to protect your privacy.")
                Spacer()
                Button("Load images") { loadImages = true }
                    .help("Load them for this email only")
                Button("Always for this sender") {
                    model.setImagesAlwaysLoad(true, for: message.fromAddress)
                }
                .help("Always load images from \(message.fromAddress)")
            }
            .font(.callout)
            .padding(8)
            .background(Color.secondary.opacity(0.1))
        } else if remembered && !model.alwaysLoadImages {
            HStack {
                Image(systemName: "photo")
                Text("Images always load from \(message.fromAddress).")
                Spacer()
                Button("Ask again") {
                    model.setImagesAlwaysLoad(false, for: message.fromAddress)
                    loadImages = false
                }
                .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.show("Copied \(text)")
    }

    private func header(_ message: MessageDetail, compact: Bool) -> some View {
        HStack(alignment: compact ? .center : .top, spacing: 10) {
            SenderAvatar(name: message.fromName, address: message.fromAddress, size: compact ? 26 : 38)
            // Name and address keep one line each and shorten with "…" in a narrow pane.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(message.fromName.isEmpty ? message.fromAddress : message.fromName)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        // Not selectable: selection would replace Sweepy's right-click menu.
                }
                .contextMenu {
                    if let onBlock {
                        Button("Block \(message.fromAddress)…", action: onBlock)
                        Divider()
                    }
                    if !message.fromName.isEmpty {
                        Button("Copy Name") { copy(message.fromName) }
                    }
                    Button("Copy Address") { copy(message.fromAddress) }
                    if !message.fromName.isEmpty {
                        Button("Copy Name and Address") { copy("\(message.fromName) <\(message.fromAddress)>") }
                    }
                }
                if compact {
                    Text(message.snippet).lineLimit(1).foregroundStyle(.secondary).font(.callout)
                } else {
                    HStack(spacing: 4) {
                        Text(message.fromAddress)
                            .foregroundStyle(.secondary).font(.callout)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Button { copy(message.fromAddress) } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Copy \(message.fromAddress)")
                    }
                    if !message.to.isEmpty {
                        Text("To: \(message.to)").foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            // Date on top, buttons below it; both keep their full size.
            VStack(alignment: .trailing, spacing: 6) {
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary).font(.caption)
                    .lineLimit(1)
                    .fixedSize()
                if !compact {
                    HStack(spacing: 6) {
                        Button { onReply(message) } label: {
                            Label("Reply", systemImage: "arrowshape.turn.up.left")
                        }
                        .help("Reply (⌘R)")
                        if let onBlock {
                            Button(action: onBlock) { Label("Block", systemImage: "hand.raised") }
                                .help("Block this sender (⇧⌘B)")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, compact ? 6 : 10)
        .contentShape(Rectangle())
    }
}

/// A web view with the email's own JavaScript off. Remote content is blocked by the page's
/// security policy (see MIME.readerHTML); clicked links open in the normal browser.
struct MailWebView: NSViewRepresentable {
    let html: String
    /// Formatted emails are shown on white, like in Gmail. Their dark-mode styles
    /// (often white logos) must then stay off, or those logos vanish on white.
    var alwaysLight = false
    /// Called with the address of the link under the pointer, or nil when there is none.
    var onHoverLink: (String?) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Sweepy's own small script, kept apart from the email (which can't run scripts).
    /// It only reports which link the pointer is over; it loads nothing.
    private static let hoverScript = """
    document.addEventListener('mouseover', function (e) {
      var a = e.target.closest ? e.target.closest('a[href]') : null;
      window.webkit.messageHandlers.hoverLink.postMessage(a ? a.href : '');
    });
    document.addEventListener('mouseleave', function () {
      window.webkit.messageHandlers.hoverLink.postMessage('');
    });
    """

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(source: Self.hoverScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        controller.add(WeakHandler(context.coordinator), contentWorld: .defaultClient, name: "hoverLink")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onHoverLink = onHoverLink
        view.appearance = alwaysLight ? NSAppearance(named: .aqua) : nil
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString(html, baseURL: nil)
    }

    /// Lets the web view hold the coordinator without keeping it alive forever.
    final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var lastHTML: String?
        var onHoverLink: (String?) -> Void = { _ in }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let link = (message.body as? String) ?? ""
            onHoverLink(link.isEmpty ? nil : link)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .other, action.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}

private enum ReaderError: LocalizedError {
    case gone
    var errorDescription: String? { "This email is no longer in Gmail." }
}
