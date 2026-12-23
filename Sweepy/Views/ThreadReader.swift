import AppKit
import SwiftUI
import WebKit

/// Shows a conversation: a header per email, and the chosen email's body.
struct ThreadReader: View {
    @EnvironmentObject var model: AppModel
    let thread: ThreadSummary
    @Binding var messages: [MessageDetail]
    var includeTrash = false
    var onBlock: () -> Void
    var onReply: (MessageDetail) -> Void

    @State private var shownID: String?
    @State private var loadImages = false
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                .font(.title2.weight(.bold))
                .textSelection(.enabled)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 10)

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
                    MailWebView(html: MIME.readerHTML(for: message, loadRemoteImages: showImages))
                }
            }
        }
        .task {
            do {
                messages = try await model.gmail.messages(inThread: thread.id, version: thread.version, includeTrash: includeTrash)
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

    private func header(_ message: MessageDetail, compact: Bool) -> some View {
        HStack(alignment: compact ? .center : .top, spacing: 10) {
            SenderAvatar(name: message.fromName, address: message.fromAddress, size: compact ? 26 : 38)
            // Name and address keep one line each and shorten with "…" in a narrow pane.
            VStack(alignment: .leading, spacing: 2) {
                Text(message.fromName.isEmpty ? message.fromAddress : message.fromName)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .contextMenu {
                        Button("Block \(message.fromAddress)…", action: onBlock)
                        Button("Copy address") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.fromAddress, forType: .string)
                        }
                    }
                if compact {
                    Text(message.snippet).lineLimit(1).foregroundStyle(.secondary).font(.callout)
                } else {
                    Text(message.fromAddress)
                        .foregroundStyle(.secondary).font(.callout)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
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
                        Button(action: onBlock) { Label("Block", systemImage: "hand.raised") }
                            .help("Block this sender (⇧⌘B)")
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

/// A web view with JavaScript off. Remote content is blocked by the page's security policy
/// (see MIME.readerHTML); clicked links open in the normal browser.
struct MailWebView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?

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
