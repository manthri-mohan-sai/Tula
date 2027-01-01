//
//  AppPageView.swift
//  Tula
//
//  A server page, drawn with Tula's own type, colours and button.
//

import SwiftUI
#if canImport(FirebaseCore)
import FirebaseCore
#endif

struct AppPageView: View {
    let message: AppMessage
    let page: AppPage

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                ForEach(Array(page.blocks.enumerated()), id: \.offset) { _, block in
                    row(block)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.xl)
            .padding(.top, 60)
            .padding(.bottom, Spacing.xl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.tulaBackground.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { closeButton }
        .presentationDragIndicator(.visible)
        .countsUse(.pages)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(page.title ?? message.title)
        .task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { AppMessageCenter.shared.count(.seen, message) }
        }
    }

    @ViewBuilder
    private func row(_ block: AppPage.Block) -> some View {
        switch block {
        case .picture(let url, let alt, let width, let height):
            AppPagePicture(url: url, alt: alt, aspect: width / height)
        case .heading(let text):
            Text(text)
                .font(.tula(.title2, weight: .bold))
                .accessibilityAddTraits(.isHeader)
        case .text(let text):
            Text(text)
                .font(.tula(.body))
                .foregroundStyle(.secondary)
        case .list(let items):
            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
                        Image(systemName: "checkmark")
                            .font(.tula(.footnote, weight: .bold))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .accessibilityHidden(true)
                        Text(item)
                            .font(.tula(.body))
                    }
                }
            }
        case .button(let label, let destination):
            Button {
                Haptics.tap()
                AppMessageCenter.shared.leavePage(message, for: destination)
            } label: {
                Text(label)
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(Color.onBrand)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.sm)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.tulaBrandFallback, in: Capsule())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .padding(.top, Spacing.sm)
        }
    }

    private var closeButton: some View {
        Button {
            Haptics.tap()
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(.regularMaterial, in: Circle())
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(Spacing.sm)
        .accessibilityLabel("Close")
    }
}

// MARK: - Picture

private struct AppPagePicture: View {
    let url: URL
    let alt: String
    let aspect: Double

    private enum Phase { case loading, loaded(UIImage), failed }
    @State private var phase = Phase.loading

    var body: some View {
        switch phase {
        case .loading:
            placeholder
                .accessibilityHidden(true)
                .task { await load() }
        case .loaded(let image):
            placeholder
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                .accessibilityElement()
                .accessibilityLabel(alt)
                .accessibilityAddTraits(.isImage)
                .accessibilityHidden(alt.isEmpty)
        case .failed:
            EmptyView()
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
            .fill(Color.secondary.opacity(0.1))
            .aspectRatio(CGFloat(aspect), contentMode: .fit)
            .frame(maxWidth: .infinity)
    }

    private func load() async {
        let image = await AppPagePictures.image(at: url)
        // Closed while loading: nothing failed.
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) { phase = image.map(Phase.loaded) ?? .failed }
    }
}

/// Loads pictures once and keeps them, so a page opened again is whole offline.
private enum AppPagePictures {
    private static let largest = 5 * 1024 * 1024

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "page-pictures")
        // One answer may take at most a twentieth of the room, so this is for pictures of up to 2 MB.
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 40 * 1024 * 1024, directory: folder)
        // A picture never changes under the same address.
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static var bucket: String? {
        #if canImport(FirebaseCore)
        FirebaseApp.app()?.options.storageBucket
        #else
        nil
        #endif
    }

    static func image(at url: URL) async -> UIImage? {
        guard AppPage.allowsPicture(url, bucket: bucket),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= largest else { return nil }
        return await UIImage(data: data)?.byPreparingForDisplay()
    }

    /// Storage never sends one on, and nowhere else is allowed.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
