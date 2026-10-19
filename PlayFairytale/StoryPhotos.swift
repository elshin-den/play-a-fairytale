import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// Photos are re-encoded before saving, so camera location and other metadata never leave this view.
enum StoryPhotoStorage {
    private static let maximumSide: CGFloat = 1600

    private static func directory() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask,
                                               appropriateFor: nil,
                                               create: true)
        let folder = base.appendingPathComponent("PlayFairytale/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func fileURL(filename: String) -> URL? {
        guard filename.hasSuffix(".jpg"),
              !filename.contains("/"), !filename.contains("\\"),
              UUID(uuidString: String(filename.dropLast(4))) != nil else { return nil }
        return try? directory().appendingPathComponent(filename)
    }

    static func data(filename: String) -> Data? {
        guard let url = fileURL(filename: filename) else { return nil }
        return try? Data(contentsOf: url)
    }

    static func image(filename: String) -> UIImage? {
        guard let bytes = data(filename: filename) else { return nil }
        return UIImage(data: bytes)
    }

    static func save(data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maximumSide),
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw StoryPhotoError.unreadable }
        return try save(image: UIImage(cgImage: thumbnail))
    }

    static func save(image: UIImage) throws -> String {
        guard image.size.width > 0, image.size.height > 0 else { throw StoryPhotoError.unreadable }
        let scale = min(1, maximumSide / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()),
                          height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard var bytes = normalized.jpegData(compressionQuality: 0.78) else {
            throw StoryPhotoError.unreadable
        }
        if bytes.count > 1_500_000, let smaller = normalized.jpegData(compressionQuality: 0.6) {
            bytes = smaller
        }
        let filename = UUID().uuidString + ".jpg"
        do {
            let url = try directory().appendingPathComponent(filename)
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return filename
        } catch {
            throw StoryPhotoError.cannotSave
        }
    }
}

private enum StoryPhotoError: LocalizedError {
    case unreadable, cannotSave

    var errorDescription: String? {
        switch self {
        case .unreadable: return "Не получилось открыть это фото. Попробуйте другое или сделайте новый снимок."
        case .cannotSave: return "Не получилось сохранить фото на iPhone. Проверьте свободное место и попробуйте ещё раз."
        }
    }
}

struct StoryPhotoInput: View {
    enum Purpose { case stage, cast }
    let contextID: String
    @Binding var photoFilename: String?
    var purpose: Purpose = .stage
    var onChange: () -> Void = {}
    var onBusyChanged: (Bool) -> Void = { _ in }

    @Environment(\.openURL) private var openURL
    @State private var selectedItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var isImporting = false
    @State private var isCheckingCamera = false
    @State private var errorMessage: String?
    @State private var offerSettings = false
    @State private var importTask: Task<Void, Never>?
    @State private var operationID = UUID()
    @State private var cameraOperationID: UUID?
    @State private var previewImage: UIImage?

    private var cameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
    private var isBusy: Bool { isImporting || isCheckingCamera || showCamera }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(purpose == .cast ? "Вы в сказке" : "Фото этого шага", systemImage: purpose == .cast ? "person.2.crop.square.stack" : "camera")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if photoFilename != nil {
                    Button(role: .destructive) {
                        cancelImport()
                        photoFilename = nil
                        onChange()
                    } label: {
                        Image(systemName: "trash")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(purpose == .cast ? "Убрать фото участников новой сказки" : "Убрать фото из этого шага")
                    .disabled(isImporting)
                }
            }

            if photoFilename != nil {
                if let photo = previewImage {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel(purpose == .cast ? "Фото участников сказки" : "Ваш снимок находки или постройки")
                } else {
                    Text("Снимок не найден на устройстве. Можно добавить его заново.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(purpose == .cast
                     ? "Сфотографируйтесь вместе: вы появитесь на рисунках как мультяшные герои рядом с любимыми персонажами. Пусть лица всех участников хорошо видны."
                     : "Покажите находку или то, что получилось: следующий шаг сказки учтёт фото.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { photoButtons }
                VStack(alignment: .leading, spacing: 10) { photoButtons }
            }
            .buttonStyle(.bordered)
            .disabled(isImporting || isCheckingCamera)

            if isImporting {
                ProgressView("Сохраняем фото…")
                    .font(.footnote)
                    .accessibilityLabel("Сохраняем фото")
            }
            if purpose == .cast {
                Text(photoFilename == nil
                     ? "Фото необязательно. После начала сказки оно будет отправляться OpenAI для создания ваших образов и иллюстраций."
                     : "Этот снимок будет основой внешности во всех рисунках новой сказки. Он отправляется OpenAI вместе с запросами; снимок и готовые рисунки сохраняются на iPhone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showCamera) {
            StoryCameraPicker(preferFrontCamera: purpose == .cast) { image in
                showCamera = false
                guard cameraOperationID == operationID, let image else { return }
                do {
                    photoFilename = try StoryPhotoStorage.save(image: image)
                    onChange()
                } catch { present(error.localizedDescription) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: selectedItem) { _, item in
            guard let item else { return }
            importPhoto(item)
        }
        .onChange(of: contextID) { _, _ in
            cancelImport()
            showCamera = false
            errorMessage = nil
        }
        .onChange(of: isBusy) { _, value in onBusyChanged(value) }
        .task(id: photoFilename) {
            previewImage = photoFilename.flatMap { StoryPhotoStorage.image(filename: $0) }
        }
        .onDisappear {
            cancelImport()
            onBusyChanged(false)
        }
        .alert("Фото", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            if offerSettings {
                Button("Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var photoButtons: some View {
        if cameraAvailable {
            Button {
                Task { await openCamera() }
            } label: {
                Label(photoFilename == nil ? (purpose == .cast ? "Сфотографироваться" : "Сфотографировать") : "Переснять", systemImage: "camera.fill")
            }
        }
        PhotosPicker(selection: $selectedItem, matching: .images, photoLibrary: .shared()) {
            Label(photoFilename == nil ? "Выбрать фото" : "Другое фото", systemImage: "photo.on.rectangle")
        }
    }

    @MainActor
    private func openCamera() async {
        guard cameraAvailable else {
            present("Камера недоступна на этом устройстве. Выберите фото из галереи.")
            return
        }
        isCheckingCamera = true
        let token = operationID
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let allowed: Bool
        if status == .notDetermined {
            allowed = await AVCaptureDevice.requestAccess(for: .video)
        } else {
            allowed = status == .authorized
        }
        isCheckingCamera = false
        guard operationID == token else { return }
        if allowed {
            cameraOperationID = token
            showCamera = true
        } else {
            present("Разрешите доступ к камере для «Играй в сказку» в настройках iPhone. Также можно выбрать готовое фото из галереи.", settings: true)
        }
    }

    @MainActor
    private func importPhoto(_ item: PhotosPickerItem) {
        cancelImport(clearSelection: false)
        let token = operationID
        isImporting = true
        importTask = Task { @MainActor in
            defer {
                if operationID == token {
                    isImporting = false
                    selectedItem = nil
                }
            }
            do {
                guard let bytes = try await item.loadTransferable(type: Data.self) else {
                    throw StoryPhotoError.unreadable
                }
                guard !Task.isCancelled, operationID == token else { return }
                photoFilename = try StoryPhotoStorage.save(data: bytes)
                onChange()
            } catch {
                guard !Task.isCancelled, operationID == token else { return }
                present(error.localizedDescription)
            }
        }
    }

    private func cancelImport(clearSelection: Bool = true) {
        importTask?.cancel()
        importTask = nil
        operationID = UUID()
        isImporting = false
        if clearSelection { selectedItem = nil }
    }

    private func present(_ message: String, settings: Bool = false) {
        offerSettings = settings
        errorMessage = message
    }
}

private struct StoryCameraPicker: UIViewControllerRepresentable {
    var preferFrontCamera = false
    let onFinish: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        if preferFrontCamera && UIImagePickerController.isCameraDeviceAvailable(.front) {
            picker.cameraDevice = .front
        }
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
