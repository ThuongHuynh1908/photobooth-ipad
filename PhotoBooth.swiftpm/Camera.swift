import AVFoundation
import AVKit
import SwiftUI
import CoreImage

// Tham số xoá phông cho hình xem trước trực tiếp
struct LiveBG {
    var mode: BGMode
    var tol: Double
    var background: CIImage?
    var accent: UIColor
}

// Hộp chứa khung hình mới nhất, dùng chung giữa các luồng
final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _buffer: CVPixelBuffer?
    private var _live: LiveBG?

    var buffer: CVPixelBuffer? {
        get { lock.lock(); defer { lock.unlock() }; return _buffer }
        set { lock.lock(); _buffer = newValue; lock.unlock() }
    }
    var live: LiveBG? {
        get { lock.lock(); defer { lock.unlock() }; return _live }
        set { lock.lock(); _live = newValue; lock.unlock() }
    }
}

// MARK: - Dịch vụ camera (camera iPad + camera ngoài UVC trên iPadOS 17)

final class CameraService: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQ = DispatchQueue(label: "booth.session")
    private let videoQ = DispatchQueue(label: "booth.video")
    private let videoOut = AVCaptureVideoDataOutput()
    private let photoOut = AVCapturePhotoOutput()
    private let box = FrameBox()
    private var outputsAdded = false
    private var frameCount = 0
    private var captureCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObs: NSKeyValueObservation?
    private var photoDelegates: [Int64: PhotoDelegate] = [:]

    @Published private(set) var device: AVCaptureDevice?
    @Published private(set) var externals: [AVCaptureDevice] = []
    @Published private(set) var processed: CGImage?
    @Published var error: String?

    var onDevicesChanged: (() -> Void)?

    override init() {
        super.init()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(devicesChanged(_:)), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        nc.addObserver(self, selector: #selector(devicesChanged(_:)), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        refreshExternals()
    }

    @objc private func devicesChanged(_ n: Notification) {
        DispatchQueue.main.async {
            self.refreshExternals()
            self.onDevicesChanged?()
        }
    }

    func refreshExternals() {
        externals = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
    }

    func start(source: CameraSource, externalID: String) {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else {
                DispatchQueue.main.async { self.error = "Chưa cho phép dùng camera. Vào Cài đặt của iPad > PhotoBooth > bật Camera." }
                return
            }
            self.sessionQ.async { self.configure(source: source, externalID: externalID) }
        }
    }

    private func pickDevice(_ source: CameraSource, _ externalID: String) -> AVCaptureDevice? {
        switch source {
        case .front, .back:
            let pos: AVCaptureDevice.Position = source == .front ? .front : .back
            let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTrueDepthCamera]
            return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: pos).devices.first
        case .external:
            let list = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified).devices
            return list.first(where: { $0.uniqueID == externalID }) ?? list.first
        case .usb:
            // Hình lấy từ máy ảnh qua PTP; camera trước vẫn chạy ngầm để nút âm lượng / remote Bluetooth hoạt động
            return AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTrueDepthCamera],
                                                    mediaType: .video, position: .front).devices.first
        }
    }

    private func configure(source: CameraSource, externalID: String) {
        guard let dev = pickDevice(source, externalID) ?? AVCaptureDevice.default(for: .video) else {
            DispatchQueue.main.async {
                self.error = source == .external
                    ? "Chưa thấy camera ngoài. Cắm capture card hoặc máy ảnh (chế độ UVC/webcam) vào cổng USB-C."
                    : "Không tìm thấy camera."
            }
            return
        }
        let isExternal = dev.deviceType == .external

        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        if !isExternal, session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        else if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        do {
            let input = try AVCaptureDeviceInput(device: dev)
            if session.canAddInput(input) { session.addInput(input) }
        } catch {
            session.commitConfiguration()
            DispatchQueue.main.async { self.error = "Không mở được camera: \(error.localizedDescription)" }
            return
        }
        if !outputsAdded {
            videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOut.alwaysDiscardsLateVideoFrames = true
            videoOut.setSampleBufferDelegate(self, queue: videoQ)
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
            outputsAdded = true
        }
        if isExternal {
            if session.outputs.contains(photoOut) { session.removeOutput(photoOut) }
        } else if !session.outputs.contains(photoOut), session.canAddOutput(photoOut) {
            session.addOutput(photoOut)
        }
        session.commitConfiguration()

        if isExternal { selectBestFormat(dev) }
        else if let maxDim = dev.activeFormat.supportedMaxPhotoDimensions.last, session.outputs.contains(photoOut) {
            photoOut.maxPhotoDimensions = maxDim
        }
        for out in [videoOut, photoOut] as [AVCaptureOutput] {
            if let c = out.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = false
            }
        }
        if !session.isRunning { session.startRunning() }
        DispatchQueue.main.async {
            self.device = dev
            self.error = nil
            self.setupRotation(dev)
        }
    }

    // Camera ngoài: chọn độ phân giải cao nhất còn chạy được >= 24 hình/giây
    private func selectBestFormat(_ dev: AVCaptureDevice) {
        let best = dev.formats
            .filter { f in f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 24 } }
            .max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
        guard let best else { return }
        do {
            try dev.lockForConfiguration()
            dev.activeFormat = best
            dev.unlockForConfiguration()
        } catch {}
    }

    private func setupRotation(_ dev: AVCaptureDevice) {
        captureCoordinator = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: nil)
        rotationObs = captureCoordinator?.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelCapture
            self?.sessionQ.async { self?.applyCaptureAngle(angle) }
        }
    }

    private func applyCaptureAngle(_ a: CGFloat) {
        for out in [videoOut, photoOut] as [AVCaptureOutput] {
            if let c = out.connection(with: .video), c.isVideoRotationAngleSupported(a) { c.videoRotationAngle = a }
        }
    }

    // MARK: Khung hình

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        box.buffer = pb
        guard let live = box.live, live.mode != .none else { return }
        frameCount += 1
        if frameCount % 2 != 0 { return }
        let ci = CIImage(cvPixelBuffer: pb)
        let bg = Imaging.fit(live.background ?? Imaging.gradient(extent: ci.extent, accent: live.accent), to: ci.extent)
        let out = Imaging.replaceBackground(ci, mode: live.mode, tol: live.tol, background: bg, accurate: false)
        if let cg = Imaging.context.createCGImage(out, from: ci.extent) {
            DispatchQueue.main.async { self.processed = cg }
        }
    }

    func setLiveBackground(_ l: LiveBG?) {
        box.live = l
        if l == nil { DispatchQueue.main.async { self.processed = nil } }
    }

    func currentFrame() -> UIImage? {
        guard let pb = box.buffer else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = Imaging.context.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // Camera iPad: chụp ảnh độ phân giải đầy đủ. Camera ngoài: lấy khung hình.
    func capturePhoto() async throws -> UIImage {
        let usePhoto = device?.deviceType != .external && session.outputs.contains(photoOut)
        if !usePhoto {
            guard let f = currentFrame() else { throw BoothError.noFrame }
            return f
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UIImage, Error>) in
            sessionQ.async {
                let settings: AVCapturePhotoSettings
                if self.photoOut.availablePhotoCodecTypes.contains(.jpeg) {
                    settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                } else {
                    settings = AVCapturePhotoSettings()
                }
                settings.maxPhotoDimensions = self.photoOut.maxPhotoDimensions
                let id = settings.uniqueID
                let d = PhotoDelegate { result in cont.resume(with: result) }
                d.done = { [weak self] in self?.sessionQ.async { self?.photoDelegates[id] = nil } }
                self.photoDelegates[id] = d
                self.photoOut.capturePhoto(with: settings, delegate: d)
            }
        }
    }
}

final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let handler: (Result<UIImage, Error>) -> Void
    var done: (() -> Void)?

    init(_ handler: @escaping (Result<UIImage, Error>) -> Void) { self.handler = handler }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            handler(.failure(error))
        } else if let data = photo.fileDataRepresentation(), let img = UIImage(data: data) {
            handler(.success(img))
        } else {
            handler(.failure(BoothError.noFrame))
        }
        done?()
    }
}

// MARK: - Hình xem trước

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var onTrigger: (() -> Void)?
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var obs: NSKeyValueObservation?
    private var deviceID: String?

    func attach(_ dev: AVCaptureDevice?) {
        guard let dev else { return }
        if dev.uniqueID != deviceID {
            deviceID = dev.uniqueID
            coordinator = AVCaptureDevice.RotationCoordinator(device: dev, previewLayer: previewLayer)
            obs = coordinator?.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.applyAngle() }
            }
        }
        applyAngle()
    }

    func applyAngle() {
        guard let c = coordinator, let conn = previewLayer.connection else { return }
        let a = c.videoRotationAngleForHorizonLevelPreview
        if conn.isVideoRotationAngleSupported(a) { conn.videoRotationAngle = a }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyAngle()
    }
}

@MainActor
struct CameraPreview: UIViewRepresentable {
    @ObservedObject var camera: CameraService
    var mirror: Bool
    var onTrigger: (() -> Void)?

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.backgroundColor = .black
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspectFill
        // Nút âm lượng của iPad hoặc remote chụp Bluetooth (gửi phím âm lượng) để bắt đầu chụp
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { [weak v] event in
                guard event.phase == .began else { return }
                MainActor.assumeIsolated { v?.onTrigger?() }
            }
            v.addInteraction(interaction)
        }
        return v
    }

    func updateUIView(_ v: PreviewView, context: Context) {
        v.onTrigger = onTrigger
        v.attach(camera.device)
        if let c = v.previewLayer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = mirror
        }
    }
}

// Xem trước kèm lớp xoá phông (nếu bật), hoặc hình trực tiếp từ máy ảnh USB
@MainActor
struct LivePreview: View {
    @EnvironmentObject var camera: CameraService
    @EnvironmentObject var tether: TetherService
    @EnvironmentObject var store: Store
    var mirror: Bool
    var onTrigger: (() -> Void)? = nil

    var body: some View {
        ZStack {
            CameraPreview(camera: camera, mirror: mirror, onTrigger: onTrigger)
                .opacity(store.cfg.camera == .usb ? 0.001 : 1)
            if store.cfg.camera == .usb {
                Color.black
                if let cg = tether.liveImage {
                    Color.clear.overlay {
                        Image(decorative: cg, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .scaleEffect(x: mirror ? -1 : 1, y: 1)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text(tether.isReady ? "Đang lấy hình từ máy ảnh…" : tether.status)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                    .foregroundStyle(.white)
                }
            } else if let cg = camera.processed {
                Color.clear.overlay {
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(x: mirror ? -1 : 1, y: 1)
                }
            }
        }
        .clipped()
    }
}

// MARK: - Phát video lặp (boomerang)

final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var looper: AVPlayerLooper?
    var url: URL?
}

@MainActor
struct LoopingVideo: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.backgroundColor = .clear
        setup(v)
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if v.url != url { setup(v) }
    }

    private func setup(_ v: PlayerView) {
        let player = AVQueuePlayer()
        player.isMuted = true
        v.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.url = url
        player.play()
    }
}
