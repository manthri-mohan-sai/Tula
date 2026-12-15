import SwiftUI
import UIKit
import PhotosUI

/// SwiftUI wrapper for receipt photo capture/selection. Routes to the
/// camera or the PhotosUI picker based on the `source` parameter.
///
/// The camera path opens Tula's own scanner (`ReceiptScannerView`): one
/// shot per receipt, cropped and flattened. VisionKit's document camera
/// was replaced because it can't be limited to a single page and always
/// needs a Save tap. The plain camera stays as the fallback for devices
/// the scanner can't run on, and PHPicker is library-only by design.
///
/// Calls `onPick` with the receipt photo, or an empty array if the user
/// cancelled.
/// The picker never dismisses itself: it is the root of a SwiftUI
/// sheet / fullScreenCover, so the caller flips the presenting state in
/// `onPick` and SwiftUI tears the picker down. (Dismissing from UIKit as
/// well made the two dismissals race and let the closing tap bleed into
/// the toolbar beneath.)
struct ReceiptPicker: UIViewControllerRepresentable {

    let source: AddExpenseView.ReceiptSource
    let onPick: ([UIImage]) -> Void
    /// Called (on the main actor, before the picker appears) when the
    /// camera was requested but isn't available on this device, so the
    /// host can tell the user why the photo library opened instead.
    var onCameraUnavailable: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        switch source {
        case .camera:
            // Scanner first: edge detection, auto-capture and a flattened,
            // cropped page — better input for OCR and Tula AI.
            if ReceiptScannerSession.isCameraAvailable {
                let scanner = UIHostingController(rootView: ReceiptScannerView(onFinish: onPick))
                scanner.view.backgroundColor = .black
                return scanner
            }
            // Plain camera where the scanner isn't supported; library when
            // there's no camera at all (simulator, restricted devices).
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                let picker = UIImagePickerController()
                picker.sourceType = .camera
                picker.delegate = context.coordinator
                picker.allowsEditing = false
                return picker
            }
            onCameraUnavailable?()
            return libraryPicker(coordinator: context.coordinator)
        case .library:
            return libraryPicker(coordinator: context.coordinator)
        }
    }

    func updateUIViewController(_ uiViewController: UIViewControllerType, context: Context) {
        // No dynamic config — the picker is fully configured at creation.
    }

    /// PHPicker config: single image, no editing, .images filter.
    private func libraryPicker(coordinator: Coordinator) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        // One photo from the library; long receipts come from the scanner.
        config.selectionLimit = 1
        // `.compatible` is the older but more predictable PHPicker
        // delivery mode. `.current` (the default) sometimes returns
        // HEIC/RAW data the way it's stored on disk, which can fail
        // to load as UIImage via the standard provider. Forcing
        // `.compatible` makes PHPicker convert to JPEG/PNG before
        // handing back the item, which loads reliably via
        // loadObject(ofClass: UIImage.self).
        config.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = coordinator
        return picker
    }

    // MARK: - Coordinator
    //
    // Bridges UIKit's two different delegate protocols (legacy UIImagePicker
    // and modern PHPicker) into a single `onPick([UIImage])` callback. The
    // scanner reports through `onPick` directly and needs no delegate.
    // The complexity lives here so the rest of the view tree doesn't have
    // to think about delegate methods or NSItemProvider gymnastics.

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
                             PHPickerViewControllerDelegate {
        let onPick: ([UIImage]) -> Void

        init(onPick: @escaping ([UIImage]) -> Void) {
            self.onPick = onPick
        }

        // MARK: UIImagePickerController (camera path)

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            onPick((info[.originalImage] as? UIImage).map { [$0] } ?? [])
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPick([])
        }

        // MARK: PHPickerViewController (library path)
        //
        // **Image loading is two-step**: try `loadObject(ofClass: UIImage)`
        // first (works for standard JPEG/PNG and `.compatible`-mode HEIC),
        // fall back to `loadDataRepresentation` for anything else.
        //
        // **Dismissal**: load BEFORE reporting — PHPicker's itemProvider
        // is backed by the picker's internal photo storage and gets
        // invalidated once the host dismisses the sheet in `onPick`.
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let providers = results.prefix(ReceiptPages.maxPages).map(\.itemProvider)
            guard !providers.isEmpty else {
                onPick([])
                return
            }
            // Load every page before reporting, keeping the selection order.
            var images = [UIImage?](repeating: nil, count: providers.count)
            let group = DispatchGroup()
            for (index, provider) in providers.enumerated() {
                group.enter()
                Self.loadImage(from: provider) { image in
                    images[index] = image
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                self?.onPick(images.compactMap { $0 })
            }
        }

        /// Standard UIImage load first (JPEG/PNG and `.compatible` HEIC);
        /// raw data for anything the provider can't hand over as UIImage.
        /// Completes on the main queue.
        private static func loadImage(from provider: NSItemProvider, completion: @escaping (UIImage?) -> Void) {
            if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    let image = object as? UIImage
                    DispatchQueue.main.async { completion(image) }
                }
                return
            }
            let typeID = provider.registeredTypeIdentifiers.first ?? "public.image"
            provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
                let image = data.flatMap { UIImage(data: $0) }
                DispatchQueue.main.async { completion(image) }
            }
        }
    }
}
