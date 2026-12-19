import SwiftUI
import Photos
import CoreImage

enum SessionKind { case photo, boomerang }

@MainActor
final class AppModel: ObservableObject {
    enum Screen { case start, shoot, review, gallery }

    @Published var screen: Screen = .start
    @Published var countdown = ""
    @Published var shotLabel = ""
    @Published var thumbs: [UIImage] = []
    @Published var slotCount = 0
    @Published var result: UIImage?
    @Published var videoURL: URL?
    @Published var filter: FilterKind = .none
    @Published var busy: String?
    @Published var toast: String?
    @Published var flash = false
    @Published var showPIN = false
    @Published var showSettings = false
    @Published var reviewLeft = 0
    @Published var previewAspect: CGFloat = 1.5

    let store: Store
    let camera: CameraService
    let tether: TetherService
    let gallery: Gallery

    private(set) var kind: SessionKind = .photo
    private(set) var item: GalleryItem?
    private var shots: [UIImage] = []
    private var layout: LayoutKind = .strip3
    private var task: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var pendingPhotosSave = false
    private var booted = false

    init() {
        store = Store()
        camera = CameraService()
        tether = TetherService()
        gallery = Gallery()
        previewAspect = store.cfg.layout.spec.aspect
        camera.onDevicesChanged = { [weak self] in
            Task { @MainActor in self?.applyCamera() }
        }
    }

    func boot() {
        guard !booted else { return }
        booted = true
        UIApplication.shared.isIdleTimerDisabled = true
        applyCamera()
        applyLive()
        if store.cfg.still != .live || store.cfg.camera == .usb { tether.start() }
    }

    func applyCamera() {
        camera.start(source: store.cfg.camera, externalID: store.cfg.externalID)
        tether.setLive(store.cfg.camera == .usb)
    }

    func applyLive() {
        let c = store.cfg
        if c.bgMode == .none { camera.setLiveBackground(nil); return }
        let bg = store.assets[.background].flatMap { $0.cgImage }.map { CIImage(cgImage: $0) }
        camera.setLiveBackground(LiveBG(mode: c.bgMode, tol: c.keyTolerance, background: bg, accent: UIColor(hex: c.accent)))
    }

    // MARK: Điều khiển

    func trigger() {
        switch screen {
        case .start: startPhoto()
        case .review: goHome()
        default: break
        }
    }

    func askSettings() {
        if store.cfg.pin.isEmpty { showSettings = true } else { showPIN = true }
    }

    func startPhoto() {
        guard screen == .start, task == nil, !showSettings, !showPIN else { return }
        task = Task {
            await runPhoto()
            task = nil
        }
    }

    func startBoomerang() {
        guard store.cfg.boomerang, screen == .start, task == nil else { return }
        task = Task {
            await runBoom()
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    func retake() {
        let k = kind
        goHome()
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if k == .boomerang { startBoomerang() } else { startPhoto() }
        }
    }

    func goHome() {
        timerTask?.cancel()
        countdown = ""
        busy = nil
        if pendingPhotosSave, let it = item { saveToPhotos(it, silent: true) }
        pendingPhotosSave = false
        previewAspect = store.cfg.layout.spec.aspect
        screen = .start
    }

    // MARK: Phiên chụp ảnh

    private func runPhoto() async {
        let cfg = store.cfg
        kind = .photo
        layout = cfg.layout
        previewAspect = layout.spec.aspect
        let n = layout.spec.slots.count
        slotCount = n
        shots = []
        thumbs = []
        item = nil
        result = nil
        videoURL = nil
        screen = .shoot
        let usb = cfg.camera == .usb
        // Nguồn "máy ảnh qua cáp USB": mặc định app bấm chụp và lấy ảnh gốc
        let still: StillSource = (usb && cfg.still == .live) ? .tetherTrigger : cfg.still
        let useTether = still != .live && tether.isReady
        if usb && !useTether {
            showToast("Máy ảnh USB chưa sẵn sàng: \(tether.status)")
            goHome()
            return
        }
        if still != .live && !useTether { showToast("Chưa kết nối máy ảnh USB, dùng camera xem trước") }
        let bgImg = store.assets[.background]
        let accent = UIColor(hex: cfg.accent)
        let mirror = cfg.mirrorOutput && !useTether
        var prep: [Task<UIImage, Never>] = []
        do {
            for i in 0..<n {
                shotLabel = n > 1 ? "Ảnh \(i + 1) / \(n)" : "Nhìn vào camera nhé!"
                if !(useTether && still == .tetherWait) {
                    try await runCountdown(i == 0 ? cfg.countdownFirst : cfg.countdownNext)
                }
                let raw = try await takeStill(still, useTether: useTether)
                doFlash()
                thumbs.append(raw)
                prep.append(Task.detached(priority: .userInitiated) {
                    Imaging.prepareShot(raw, mirror: mirror, mode: cfg.bgMode, tol: cfg.keyTolerance, background: bgImg, accent: accent)
                })
                countdown = i < n - 1 ? "Tuyệt!" : "Xong!"
                try await Task.sleep(nanoseconds: 700_000_000)
                countdown = ""
            }
            busy = "Đang ghép ảnh…"
            var ready: [UIImage] = []
            for t in prep { ready.append(await t.value) }
            shots = ready
            filter = cfg.filter
            try await renderPhoto()
            busy = nil
            openReview()
            if cfg.autoPrint { printResult() }
        } catch {
            fail(error)
        }
    }

    private func takeStill(_ still: StillSource, useTether: Bool) async throws -> UIImage {
        if useTether && still == .tetherTrigger {
            countdown = ""
            shotLabel = "Máy ảnh đang chụp…"
            return try await tether.capture()
        }
        if useTether && still == .tetherWait {
            countdown = ""
            shotLabel = "Bấm nút chụp trên máy ảnh hoặc remote"
            return try await tether.waitForImage(timeout: 90)
        }
        return try await camera.capturePhoto()
    }

    private func renderPhoto() async throws {
        let cfg = store.cfg
        let logo = store.assets[.logo], overlay = store.assets[.overlay]
        let s = shots, l = layout, f = filter
        let img = await Task.detached(priority: .userInitiated) {
            Imaging.compose(shots: s, layout: l, filter: f, cfg: cfg, logo: logo, overlay: overlay)
        }.value
        guard let data = img.jpegData(compressionQuality: 0.92) else { throw BoothError.noFrame }
        if let it = item { gallery.replace(it, data: data) }
        else { item = gallery.add(data: data, ext: "jpg", isVideo: false, layout: l) }
        result = img
        pendingPhotosSave = cfg.autoSavePhotos
    }

    func setFilter(_ f: FilterKind) {
        guard kind == .photo, f != filter, busy == nil else { return }
        filter = f
        touchReview()
        Task {
            busy = "Đang áp bộ lọc…"
            try? await renderPhoto()
            busy = nil
        }
    }

    // MARK: Boomerang

    private func runBoom() async {
        let cfg = store.cfg
        kind = .boomerang
        previewAspect = 0.8
        slotCount = 0
        thumbs = []
        item = nil
        result = nil
        videoURL = nil
        screen = .shoot
        do {
            shotLabel = "Boomerang: chuẩn bị tạo dáng!"
            try await runCountdown(cfg.countdownFirst)
            shotLabel = "Chuyển động nào!"
            var frames: [UIImage] = []
            for _ in 0..<24 {
                try Task.checkCancellation()
                let f = cfg.camera == .usb ? tether.currentLiveFrame() : camera.currentFrame()
                if let f { frames.append(f) }
                try await Task.sleep(nanoseconds: 70_000_000)
            }
            busy = "Đang tạo boomerang…"
            let captured = frames
            let bgImg = store.assets[.background], logo = store.assets[.logo]
            let accent = UIColor(hex: cfg.accent)
            let mirror = cfg.mirrorPreview
            let url = try await Task.detached(priority: .userInitiated) { () async throws -> URL in
                let prepped = captured.map {
                    Imaging.prepareShot($0, mirror: mirror, mode: cfg.bgMode, tol: cfg.keyTolerance,
                                        background: bgImg, accent: accent, accurate: false)
                }
                return try await Imaging.boomerang(frames: prepped, cfg: cfg, logo: logo, filter: cfg.filter)
            }.value
            let data = try Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)
            let it = gallery.add(data: data, ext: "mp4", isVideo: true, layout: nil)
            item = it
            videoURL = gallery.url(it)
            busy = nil
            pendingPhotosSave = cfg.autoSavePhotos
            openReview()
        } catch {
            fail(error)
        }
    }

    // MARK: Màn hình kết quả

    func openReview() {
        screen = .review
        resetTimer()
    }

    private func resetTimer() {
        timerTask?.cancel()
        let t = store.cfg.reviewTimeout
        reviewLeft = t
        guard t > 0 else { return }
        timerTask = Task {
            while !Task.isCancelled && reviewLeft > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                reviewLeft -= 1
            }
            if !Task.isCancelled && screen == .review { goHome() }
        }
    }

    func touchReview() {
        if store.cfg.reviewTimeout > 0 { reviewLeft = store.cfg.reviewTimeout }
    }

    func printResult() {
        guard kind == .photo, let img = result else { return }
        printImage(img, layout: layout)
    }

    func printImage(_ img: UIImage, layout: LayoutKind?) {
        let shape = layout?.spec.shape ?? .portrait
        let stripURL = store.cfg.stripPrinterURL ?? ""
        let url = (shape == .strip && !stripURL.isEmpty) ? stripURL : store.cfg.printerURL
        if !url.isEmpty { showToast("Đang gửi lệnh in…") }
        PrintManager.shared.print(img, shape: shape, copies: store.cfg.copies, printerURL: url) { [weak self] err in
            if let err { self?.showToast(err) }
        }
    }

    func saveToPhotos(_ it: GalleryItem, silent: Bool = false) {
        let url = gallery.url(it)
        let isVideo = it.isVideo
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in if !silent { self.showToast("Chưa cho phép lưu vào Ảnh (Cài đặt > PhotoBooth > Ảnh)") } }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let r = PHAssetCreationRequest.forAsset()
                r.addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }) { ok, err in
                Task { @MainActor in
                    if !silent { self.showToast(ok ? "Đã lưu vào Ảnh" : (err?.localizedDescription ?? "Không lưu được")) }
                }
            }
        }
    }

    // MARK: Tiện ích

    private func runCountdown(_ n: Int) async throws {
        for k in stride(from: max(1, n), to: 0, by: -1) {
            countdown = "\(k)"
            if store.cfg.sound { Beeper.shared.beep(k == 1 ? 880 : 660) }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        countdown = ""
    }

    private func doFlash() {
        flash = true
        Task {
            try? await Task.sleep(nanoseconds: 140_000_000)
            flash = false
        }
    }

    private func fail(_ e: Error) {
        busy = nil
        if !(e is CancellationError) { showToast(e.localizedDescription) }
        goHome()
    }

    func showToast(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if toast == s { toast = nil }
        }
    }
}
