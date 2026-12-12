import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import Vision

/// Reports the decoded text exactly once. The presenter decides what to do with it and dismisses the sheet.
struct SourceQRScanner: View {
    let onResult: (String) -> Void
    let onCancel: () -> Void

    init(onResult: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onResult = onResult
        self.onCancel = onCancel
    }

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var camera = SourceQRCamera()
    @State private var cameraRun: UUID?
    @State private var cameraStatus = "正在启动相机…"
    @State private var showingPhotos = false
    @State private var photo: PhotosPickerItem?
    @State private var photoError: String?
    @State private var finished = false

    private var shouldScan: Bool {
        scenePhase == .active && !finished && !showingPhotos && photo == nil && photoError == nil
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button("取消") { finish(nil) }
                    .accessibilityIdentifier("source.qr.cancel")
                Spacer()
                Button {
                    showingPhotos = true
                    photoError = nil
                } label: {
                    Label("相册", systemImage: "photo")
                }
                .disabled(photo != nil)
                .accessibilityIdentifier("source.qr.photo")
            }
            .padding(.horizontal)
            .overlay { Text("扫描书源").font(.headline).allowsHitTesting(false) }

            ZStack {
                SourceQRPreview(session: camera.session)
                if photo != nil {
                    ProgressView("正在识别图片…").tint(.white)
                } else if let photoError {
                    VStack(spacing: 16) {
                        Text(photoError)
                        Button("继续扫描") { self.photoError = nil }.buttonStyle(.bordered)
                    }
                    .padding().background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 16))
                } else {
                    Text(cameraStatus)
                        .padding().background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom)
                }
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .background(.black)
        }
        .padding(.top)
        .photosPicker(isPresented: $showingPhotos, selection: $photo, matching: .images)
        .onAppear { updateCamera(shouldScan) }
        .onDisappear { updateCamera(false) }
        .onChange(of: shouldScan) { updateCamera($0) }
        .task(id: showingPhotos ? nil : photo) {
            guard !showingPhotos, let photo else { return }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                try Task.checkCancellation()
                let text = try await Task.detached(priority: .userInitiated) {
                    let request = VNDetectBarcodesRequest()
                    request.symbologies = [.qr]
                    try VNImageRequestHandler(data: data, options: [:]).perform([request])
                    return request.results?.compactMap(\.payloadStringValue).first { !$0.isEmpty }
                }.value
                guard !Task.isCancelled, !finished else { return }
                if let text { finish(text); return }
                photoError = "图片中未识别到二维码，请选择清晰完整的图片。"
            } catch {
                guard !Task.isCancelled, !finished else { return }
                photoError = "无法读取或识别这张图片，请重新选择。"
            }
            self.photo = nil
        }
    }

    private func updateCamera(_ active: Bool) {
        guard active else {
            cameraRun = nil
            camera.stop()
            return
        }
        guard cameraRun == nil else { return }
        let run = UUID()
        cameraRun = run
        cameraStatus = "正在启动相机…"
        camera.start { event in
            guard cameraRun == run, shouldScan else { return }
            switch event {
            case .status(let message): cameraStatus = message
            case .code(let text): finish(text)
            }
        }
    }

    private func finish(_ text: String?) {
        guard !finished else { return }
        finished = true
        updateCamera(false)
        if let text { onResult(text) } else { onCancel() }
    }
}

private struct SourceQRPreview: UIViewRepresentable {
    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let orientation = window?.windowScene?.interfaceOrientation,
                  let video = AVCaptureVideoOrientation(rawValue: orientation.rawValue),
                  let connection = preview.connection, connection.isVideoOrientationSupported,
                  connection.videoOrientation != video else { return }
            connection.videoOrientation = video
        }
    }

    let session: AVCaptureSession
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = session
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {}
}

/// Configuration, start/stop, permission resumption and metadata callbacks share one serial queue.
private final class SourceQRCamera: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum Event: Sendable { case status(String), code(String) }
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "mtsk.source.qr.camera", qos: .userInitiated)
    private var callback: (@MainActor (Event) -> Void)?
    private var permissionRequest: UUID?

    func start(_ receive: @escaping @MainActor (Event) -> Void) {
        queue.async { [self] in
            callback = receive
            guard let device = AVCaptureDevice.default(for: .video) else {
                send(.status("此设备没有可用相机，请从相册选择二维码。")); return
            }
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                let request = UUID()
                permissionRequest = request
                AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                    guard let self else { return }
                    self.queue.async {
                        guard self.permissionRequest == request else { return }
                        self.permissionRequest = nil
                        self.run(device)
                    }
                }
            } else {
                run(device)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            permissionRequest = nil
            callback = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    private func run(_ device: AVCaptureDevice) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            send(.status("相机访问受限。请在系统设置中允许使用相机，或从相册选择二维码。")); return
        }
        if session.inputs.isEmpty {
            guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                send(.status("无法使用相机，请从相册选择二维码。")); return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) { session.addOutput(output) }
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                if session.outputs.contains(output) { session.removeOutput(output) }
                session.removeInput(input)
                send(.status("相机不支持二维码识别，请从相册选择图片。")); return
            }
            output.setMetadataObjectsDelegate(self, queue: queue)
            output.metadataObjectTypes = [.qr]
        }
        session.startRunning()
        send(.status(session.isRunning ? "将相机对准书源二维码" : "相机启动失败，请从相册选择二维码。"))
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard callback != nil else { return }
        for case let code as AVMetadataMachineReadableCodeObject in objects where code.type == .qr {
            guard let text = code.stringValue, !text.isEmpty else { continue }
            send(.code(text))
            callback = nil
            break
        }
    }

    private func send(_ event: Event) {
        guard let callback else { return }
        DispatchQueue.main.async { callback(event) }
    }
}
