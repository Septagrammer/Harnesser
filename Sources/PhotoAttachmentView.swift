import SwiftUI
import PhotosUI
import AVFoundation
import ImageIO

struct PhotoAttachmentButton: View {
    let session: ChatSession
    @State private var library = false
    @State private var camera = false
    @State private var selection: [PhotosPickerItem] = []
    var body: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") { library = true }
            Button("Take Photo", systemImage: "camera") {
                Task {
                    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                        session.error = "Camera is unavailable on this device."; return
                    }
                    guard await AVCaptureDevice.requestAccess(for: .video) else {
                        session.error = "Allow camera access in Settings → Harnesser to take a photo."; return
                    }
                    camera = true
                }
            }
        } label: { Image(systemName: "plus").font(.title3).frame(width: 44, height: 44) }
        .accessibilityLabel("Attach photo")
        .disabled(session.running || session.importingPhotos || session.photos.count >= 4 || DictationController.shared.active)
        .photosPicker(isPresented: $library, selection: $selection, maxSelectionCount: max(1, 4 - session.photos.count), matching: .images)
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            Task {
                await session.importPhotos {
                    var data: [Data] = []
                    for item in items {
                        guard let bytes = try await item.loadTransferable(type: Data.self) else { throw ChatPhotoError.invalid }
                        data.append(bytes)
                    }
                    return data
                }
                selection = []
            }
        }
        .sheet(isPresented: $camera) {
            CameraCapture { image in
                camera = false
                guard let image else { return }
                Task {
                    await session.importPhotos {
                        guard let data = image.jpegData(compressionQuality: 0.9) else { throw ChatPhotoError.invalid }
                        return [data]
                    }
                }
            }.ignoresSafeArea()
        }
    }
}

private struct CameraCapture: UIViewControllerRepresentable {
    let complete: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(complete: complete) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let complete: (UIImage?) -> Void
        init(complete: @escaping (UIImage?) -> Void) { self.complete = complete }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { complete(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            complete(info[.originalImage] as? UIImage)
        }
    }
}

struct ChatPhotoStrip: View {
    let photos: [ChatPhoto]
    let session: ChatSession
    var editable = false
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(photos) { photo in
                    ZStack(alignment: .topTrailing) {
                        PhotoThumbnail(url: session.photoURL(photo))
                        if editable {
                            Button { Task { await session.removePhoto(photo) } } label: {
                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.7)).frame(width: 44, height: 44)
                            }.accessibilityLabel("Remove photo").disabled(session.importingPhotos || session.running)
                        }
                    }
                }
            }
        }.scrollIndicators(.hidden)
    }
}

struct PhotoThumbnail: View {
    let url: URL?
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else if failed { Image(systemName: "photo.badge.exclamationmark") }
            else { ProgressView() }
        }
        .frame(width: 84, height: 84).clipped()
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel(failed ? "Photo unavailable" : "Attached photo")
        .task(id: url) {
            image = nil; failed = false
            let bytes: Data? = await Task.detached {
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 252] as CFDictionary) else { return nil }
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(destination, cg, nil)
                guard CGImageDestinationFinalize(destination) else { return nil }
                return data as Data
            }.value
            guard !Task.isCancelled else { return }
            image = bytes.flatMap(UIImage.init(data:)); failed = image == nil
        }
    }
}
