import SwiftUI
import SafariServices

extension TulaLegal {
    /// Whether a link points at one of Tula's own pages (terms, privacy).
    static func isOwnPage(_ url: URL) -> Bool {
        url.host() == URL(string: baseURLString)?.host()
    }
}

extension View {
    /// Opens links to Tula's own pages in an in-app browser sheet instead of
    /// leaving for Safari. Other links behave as usual. Applies to `Link`s and
    /// Markdown links in `Text` inside this view.
    func opensLegalPagesInApp() -> some View {
        modifier(InAppLegalPages())
    }
}

private struct InAppLegalPages: ViewModifier {
    @State private var page: LegalPageURL?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard TulaLegal.isOwnPage(url) else { return .systemAction }
                page = LegalPageURL(url: url)
                return .handled
            })
            .sheet(item: $page) { page in
                SafariView(url: page.url)
                    .ignoresSafeArea()
            }
    }
}

private struct LegalPageURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// SFSafariViewController: Safari's renderer and reader, inside Tula.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.preferredControlTintColor = UIColor(Color.tulaBrandFallback)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
