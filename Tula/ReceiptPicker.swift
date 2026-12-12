import SwiftUI
import UIKit
import PhotosUI
import VisionKit

/// SwiftUI wrapper for receipt photo capture/selection. Routes to the
/// camera or the PhotosUI picker based on the `source` parameter.
///
/// Why two pickers and not just PHPickerViewController? PHPicker doesn't
/// support the camera (it's library-only by design). For camera capture
/// we need the older UIImagePickerController, which is also the only
/// path for "take a photo right now."
///
/// Calls `onPick` with the chosen image, or nil if the user cancelled.
/// The picker never dismisses itself: it is the root of a SwiftUI
/// sheet / fullScreenCover, so the caller flips the presenting state in
/// `onPick` and SwiftUI tears the picker down. (Dismissing from UIKit as
/// well made the two dismissals race and let the closing tap bleed into
/// the toolbar beneath.)
struct ReceiptPicker: UIViewControllerRepresentable {

    let source: AddExpenseView.ReceiptSource
    let onPick: (UIImage?) -> Void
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
            // Document scanner first: edge detection, auto-capture and a
            // flattened, cropped page — better input for OCR and Tula AI.
            if VNDocumentCameraViewController.isSupported {
                let scanner = VNDocumentCameraViewController()
                scanner.delegate = context.coordinator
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
    // and modern PHPicker) into a single `onPick(UIImage?)` callback.
    // The complexity lives here so the rest of the view tree doesn't have
    // to think about delegate methods or NSItemProvider gymnastics.

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
                             PHPickerViewControllerDelegate, VNDocumentCameraViewControllerDelegate {
        let onPick: (UIImage?) -> Void

        init(onPick: @escaping (UIImage?) -> Void) {
            self.onPick = onPick
        }

        // MARK: UIImagePickerController (camera path)

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey : Any]) {
            onPick(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPick(nil)
        }

        // MARK: VNDocumentCameraViewController (scanner path)
        //
        // A long receipt can be scanned as several pages; only the first is
        // used for now.

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            onPick(scan.pageCount > 0 ? scan.imageOfPage(at: 0) : nil)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onPick(nil)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) {
            onPick(nil)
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
            // User tapped Cancel — empty results, propagate nil.
            guard let provider = results.first?.itemProvider else {
                onPick(nil)
                return
            }

            // Strategy 1: standard UIImage load. Works for the vast
            // majority of photos.
            if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                    let image = object as? UIImage
                    DispatchQueue.main.async {
                        self?.onPick(image)
                    }
                }
                return
            }

            // Strategy 2: fall back to raw data → UIImage manually.
            // Some HEIC/RAW photos don't conform to UIImage class
            // through the provider but ARE decodable via UIImage(data:).
            // Try the public.image type which covers most formats.
            let typeID = provider.registeredTypeIdentifiers.first ?? "public.image"
            provider.loadDataRepresentation(forTypeIdentifier: typeID) { [weak self] data, _ in
                let image = data.flatMap { UIImage(data: $0) }
                DispatchQueue.main.async {
                    self?.onPick(image)
                }
            }
        }
    }
}
