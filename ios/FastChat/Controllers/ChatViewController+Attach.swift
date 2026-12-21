import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Where attachments come from: the photo library, the camera, Files, and the
/// clipboard.
extension ChatViewController: PHPickerViewControllerDelegate, UIImagePickerControllerDelegate,
    UINavigationControllerDelegate, UIDocumentPickerDelegate {

    func pickPhotos() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 10
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        for (i, result) in results.enumerated() {
            let provider = result.itemProvider
            let name = (provider.suggestedName ?? "photo \(i + 1)") + ".jpg"
            guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
            provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async { self?.add(image: image, name: name) }
            }
        }
    }

    func takePhoto() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            showMessage("This device has no camera FastChat can use.")
            return
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        present(picker, animated: true)
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        if let image = info[.originalImage] as? UIImage { add(image: image, name: "photo.jpg") }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    func pickFiles() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for url in urls {
            guard let data = try? Data(contentsOf: url) else {
                showMessage("\(url.lastPathComponent) could not be read.")
                continue
            }
            // Photos in HEIC go as JPEG, which models take.
            if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .heic) || type.conforms(to: .heif),
               let image = UIImage(data: data) {
                add(image: image, name: url.deletingPathExtension().lastPathComponent + ".jpg")
            } else {
                add(name: url.lastPathComponent, data: data)
            }
        }
    }

    func pasteAttachment() {
        let board = UIPasteboard.general
        if let image = board.image {
            add(image: image, name: "pasted image.jpg")
        } else if let url = board.url, url.isFileURL, let data = try? Data(contentsOf: url) {
            add(name: url.lastPathComponent, data: data)
        } else {
            showMessage("There is no image or file to paste.")
        }
    }
}
