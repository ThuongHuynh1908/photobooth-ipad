import ImageCaptureCore
import UIKit

// Điều khiển máy ảnh qua cáp USB (giao thức PTP) bằng ImageCaptureCore.
//
// Trên iPadOS, Apple không có lệnh chụp chuẩn (requestTakePicture chỉ có trên macOS),
// nên app gửi lệnh PTP riêng của từng hãng qua requestSendPTPCommand:
//   • Canon EOS (DSLR + R): RemoteRelease, ảnh chụp vào RAM rồi tải thẳng về,
//     xem trước trực tiếp bằng GetViewFinderData.
//   • Sony Alpha (a7 III…) ở chế độ "PC Remote": bấm nút ảo half/full,
//     ảnh lấy từ đối tượng 0xFFFFC001, xem trước từ 0xFFFFC002.
//   • Hãng khác: InitiateCapture chuẩn, chờ ảnh mới xuất hiện trên thẻ.
// Mã lệnh tham khảo từ libgphoto2 (camlibs/ptp2).

enum CameraVendor { case canon, sony, other }

// Khoá để các lệnh PTP chạy lần lượt (xem trước và chụp không chen nhau)
actor PTPGate {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !locked { locked = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}

final class LiveBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _image: UIImage?
    var image: UIImage? {
        get { lock.lock(); defer { lock.unlock() }; return _image }
        set { lock.lock(); _image = newValue; lock.unlock() }
    }
}

struct PTPResult {
    let code: Int     // 0x2001 = OK, -1 = lỗi gửi lệnh
    let data: Data
    var ok: Bool { code == 0x2001 || code == 0 }
}

final class TetherService: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate, @unchecked Sendable {
    @Published private(set) var cameraName: String?
    @Published private(set) var status = "Chưa bật kết nối máy ảnh USB"
    @Published private(set) var ready = false
    @Published private(set) var liveImage: CGImage?

    var isReady: Bool { camera != nil && ready }
    private(set) var vendor: CameraVendor = .other

    private var browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var started = false
    private var prepared = false
    private var known = Set<String>()
    private var waiter: CheckedContinuation<UIImage, Error>?
    private var token = 0
    private let gate = PTPGate()
    private let liveBox = LiveBox()
    private var liveWanted = false
    private var liveTask: Task<Void, Never>?
    private var capturing = false
    private var evfOn = false
    private let dlDir = FileManager.default.temporaryDirectory.appendingPathComponent("tether", isDirectory: true)

    // MARK: Kết nối

    func start() {
        guard !started else { return }
        started = true
        try? FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        browser.delegate = self
        status = "Đang tìm máy ảnh qua USB…"
        requestAuthorization { [weak self] in self?.browser.start() }
    }

    func restart() {
        stopLiveLoop()
        browser.stop()
        camera?.requestCloseSession()
        camera = nil
        ready = false
        prepared = false
        evfOn = false
        cameraName = nil
        started = false
        browser = ICDeviceBrowser()
        start()
        if liveWanted { startLiveLoop() }
    }

    // Quyền đọc/điều khiển máy ảnh (iPadOS 14+). Gọi qua runtime để không phụ thuộc phiên bản SDK.
    private func requestAuthorization(_ done: @escaping () -> Void) {
        let sels = ["requestContentsAuthorizationWithCompletion:", "requestControlAuthorizationWithCompletion:"]
            .map { NSSelectorFromString($0) }
            .filter { browser.responds(to: $0) }
        guard !sels.isEmpty else { done(); return }
        let group = DispatchGroup()
        for sel in sels {
            group.enter()
            let block: @convention(block) (AnyObject?) -> Void = { _ in group.leave() }
            _ = browser.perform(sel, with: unsafeBitCast(block, to: AnyObject.self))
        }
        group.notify(queue: .main, execute: done)
    }

    private func detectVendor(_ cam: ICCameraDevice) -> CameraVendor {
        let name = (cam.name ?? "").lowercased()
        var vid = 0
        let sel = NSSelectorFromString("usbVendorID")
        if cam.responds(to: sel), let v = cam.value(forKey: "usbVendorID") as? Int { vid = v }
        if vid == 0x04A9 || name.contains("canon") { return .canon }
        if vid == 0x054C || name.contains("sony") || name.contains("ilce") || name.contains("dsc-") { return .sony }
        return .other
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard camera == nil, let cam = device as? ICCameraDevice else { return }
        camera = cam
        vendor = detectVendor(cam)
        cam.delegate = self
        cameraName = cam.name
        status = "Đang mở kết nối với \(cam.name ?? "máy ảnh")…"
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        if device === camera { lost() }
    }

    func didRemove(_ device: ICDevice) {
        if device === camera { lost() }
    }

    private func lost() {
        camera = nil
        ready = false
        prepared = false
        evfOn = false
        cameraName = nil
        liveImage = nil
        liveBox.image = nil
        status = "Máy ảnh đã ngắt kết nối"
        fail(BoothError.tether("Máy ảnh đã ngắt kết nối"))
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error {
            status = "Không mở được kết nối: \(error.localizedDescription)"
            return
        }
        status = "Đang chuẩn bị máy ảnh…"
        // Máy Sony ở chế độ PC Remote không có danh sách ảnh, nên không chờ catalog
        Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await self.prepareCamera()
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        ready = false
        prepared = false
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        known = Set((device.mediaFiles ?? []).compactMap { $0.name })
    }

    // Lệnh khởi tạo riêng từng hãng
    private func prepareCamera() async {
        guard !prepared, camera != nil else { return }
        prepared = true
        switch vendor {
        case .canon:
            _ = await ptp(0x9114, [1])                       // SetRemoteMode
            _ = await ptp(0x9115, [1])                       // SetEventMode
            _ = await canonSetProp(0xD11C, 4)                // CaptureDestination = máy chủ (RAM, tải thẳng về)
            _ = await ptp(0x911A, [0x0FFF_FFFF, 0x1000, 1])  // PCHDDCapacity: báo còn nhiều chỗ trống
            _ = await ptp(0x9116)                            // GetEvent: xả hàng đợi sự kiện
        case .sony:
            _ = await ptp(0x9201, [1, 0, 0])                 // SDIO Connect bước 1
            _ = await ptp(0x9201, [2, 0, 0])                 // bước 2
            _ = await ptp(0x9202, [0xC8])                    // GetExtDeviceInfo
            _ = await ptp(0x9201, [3, 0, 0])                 // bước 3
            _ = await sonySetProp(0xD222, 0x11)              // Lưu ảnh: PC + thẻ (nếu máy hỗ trợ)
        case .other:
            break
        }
        await MainActor.run {
            self.ready = true
            self.status = "Sẵn sàng: \(self.cameraName ?? "máy ảnh")"
        }
    }

    // MARK: Ảnh mới xuất hiện trên thẻ (hãng khác / chế độ "chờ ảnh")

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        for item in items {
            guard let file = item as? ICCameraFile, let name = file.name, !known.contains(name) else { continue }
            known.insert(name)
            guard waiter != nil else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            guard ["jpg", "jpeg", "heic", "heif"].contains(ext) else { continue }
            download(file)
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}

    private func download(_ file: ICCameraFile) {
        guard let cam = camera else { return }
        let opts: [ICDownloadOption: Any] = [.downloadsDirectoryURL: dlDir, .overwrite: true]
        cam.requestDownloadFile(file, options: opts, downloadDelegate: self,
                                didDownloadSelector: #selector(tetherFileSaved(_:error:options:contextInfo:)),
                                contextInfo: nil)
    }

    @objc func tetherFileSaved(_ file: ICCameraFile, error: NSError?, options: NSDictionary?, contextInfo: UnsafeMutableRawPointer?) {
        let saved = (options?[ICDownloadOption.savedFilename.rawValue] as? String) ?? file.name ?? ""
        let url = dlDir.appendingPathComponent(saved)
        DispatchQueue.main.async {
            if let error { self.fail(error); return }
            guard let data = try? Data(contentsOf: url), let img = UIImage(data: data) else {
                self.fail(BoothError.tether("Không đọc được ảnh. Hãy đặt máy chụp JPEG hoặc RAW+JPEG."))
                return
            }
            try? FileManager.default.removeItem(at: url)
            self.succeed(img)
        }
    }

    private func succeed(_ img: UIImage) {
        if let w = waiter { waiter = nil; w.resume(returning: img) }
    }

    private func fail(_ e: Error) {
        if let w = waiter { waiter = nil; w.resume(throwing: e) }
    }

    // Chờ ảnh khi bấm nút chụp trên máy / remote (với Canon & Sony thì tự hỏi máy ảnh)
    func waitForImage(timeout: TimeInterval) async throws -> UIImage {
        guard isReady else { throw BoothError.tether("Chưa kết nối máy ảnh qua USB.") }
        switch vendor {
        case .canon: return try await canonCollect(timeout: timeout)
        case .sony: return try await sonyCollect(timeout: timeout)
        case .other: return try await waitForCardImage(timeout: timeout)
        }
    }

    private func waitForCardImage(timeout: TimeInterval) async throws -> UIImage {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<UIImage, Error>) in
                DispatchQueue.main.async {
                    self.fail(CancellationError())
                    self.waiter = c
                    self.token += 1
                    let t = self.token
                    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                        if self.token == t { self.fail(BoothError.tether("Hết thời gian chờ ảnh từ máy ảnh.")) }
                    }
                }
            }
        } onCancel: {
            DispatchQueue.main.async { self.fail(CancellationError()) }
        }
    }

    // MARK: Chụp từ app

    func capture(timeout: TimeInterval = 20) async throws -> UIImage {
        guard camera != nil, isReady else { throw BoothError.tether("Chưa kết nối máy ảnh qua USB.") }
        capturing = true
        defer { capturing = false }
        switch vendor {
        case .canon:
            _ = await ptp(0x9116)                                  // xả sự kiện cũ
            let on = await ptp(0x9128, [3, 0])                     // RemoteReleaseOn: nhấn hết
            try? await Task.sleep(nanoseconds: 250_000_000)
            _ = await ptp(0x9129, [3])                             // RemoteReleaseOff
            if !on.ok, !(await ptp(0x910F)).ok {                   // RemoteRelease (EOS đời cũ)
                throw BoothError.tether("Máy Canon không nhận lệnh chụp. Kiểm tra: bật máy, có thẻ nhớ, ống kính để AF.")
            }
            return try await canonCollect(timeout: timeout)
        case .sony:
            _ = await sonyControl(0xD2C1, 2)                       // nhấn nửa: lấy nét
            try? await Task.sleep(nanoseconds: 450_000_000)
            _ = await sonyControl(0xD2C2, 2)                       // nhấn hết
            try? await Task.sleep(nanoseconds: 150_000_000)
            _ = await sonyControl(0xD2C2, 1)                       // nhả
            _ = await sonyControl(0xD2C1, 1)
            return try await sonyCollect(timeout: timeout)
        case .other:
            async let img = waitForCardImage(timeout: timeout)
            try await Task.sleep(nanoseconds: 150_000_000)
            if !(await ptp(0x100E, [0, 0])).ok {                    // InitiateCapture
                throw BoothError.tether("Máy ảnh không nhận lệnh chụp từ app. Hãy dùng chế độ \"chờ ảnh\".")
            }
            return try await img
        }
    }

    // Canon: đọc sự kiện ObjectAdded, tải ảnh JPEG từ RAM máy ảnh
    private func canonCollect(timeout: TimeInterval) async throws -> UIImage {
        let deadline = Date().addingTimeInterval(timeout)
        var sawRaw = false
        while Date() < deadline {
            try Task.checkCancellation()
            let ev = await ptp(0x9116)
            for (handle, format) in parseCanonObjects(ev.data) {
                if format != 0 && format != 0x3801 {
                    sawRaw = true
                    _ = await ptp(0x9117, [handle])                // bỏ qua file RAW
                    continue
                }
                let obj = await ptp(0x1009, [handle])              // GetObject
                _ = await ptp(0x9117, [handle])                    // TransferComplete
                if let img = UIImage(data: obj.data) { return img }
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw BoothError.tether(sawRaw
            ? "Máy Canon đang chụp RAW. Hãy đặt chất lượng ảnh JPEG hoặc RAW+JPEG."
            : "Hết thời gian chờ ảnh từ máy Canon.")
    }

    private func parseCanonObjects(_ d: Data) -> [(UInt32, UInt16)] {
        var out: [(UInt32, UInt16)] = []
        var i = 0
        while i + 8 <= d.count {
            let size = Int(u32(d, i)), type = u32(d, i + 4)
            if size < 8 || i + size > d.count { break }
            if size == 8 && type == 0 { break }
            if type == 0xC181 && size >= 0x14 {
                out.append((u32(d, i + 8), u16(d, i + 0x10)))      // ObjectAddedEx: handle, định dạng
            } else if type == 0xC1A7 && size >= 0x0C {
                out.append((u32(d, i + 8), 0))                     // ObjectAddedEx64 (R đời mới)
            }
            i += size
        }
        return out
    }

    // Sony: ảnh mới nằm ở đối tượng 0xFFFFC001
    private func sonyCollect(timeout: TimeInterval) async throws -> UIImage {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            let info = await ptp(0x1008, [0xFFFF_C001])            // GetObjectInfo
            if info.code == 0x2001, info.data.count >= 12, u32(info.data, 8) > 0 {
                let obj = await ptp(0x1009, [0xFFFF_C001])         // GetObject
                if let img = UIImage(data: obj.data) ?? jpegSlice(obj.data).flatMap({ UIImage(data: $0) }) { return img }
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        throw BoothError.tether("Hết thời gian chờ ảnh từ máy Sony. Kiểm tra: USB Connection = PC Remote, Still Img. Save Dest. = PC Only hoặc PC+Camera, ảnh JPEG.")
    }

    // MARK: Xem trước trực tiếp qua USB

    func setLive(_ on: Bool) {
        liveWanted = on
        if on { start(); startLiveLoop() } else { stopLiveLoop() }
    }

    func currentLiveFrame() -> UIImage? { liveBox.image }

    private func startLiveLoop() {
        guard liveTask == nil else { return }
        liveTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.isReady || self.capturing || self.vendor == .other {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                let frame = await self.fetchLiveFrame()
                if let frame, let cg = frame.cgImage {
                    self.liveBox.image = frame
                    await MainActor.run { self.liveImage = cg }
                    try? await Task.sleep(nanoseconds: 40_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
        }
    }

    private func stopLiveLoop() {
        liveTask?.cancel()
        liveTask = nil
        if vendor == .canon && evfOn {
            evfOn = false
            Task { _ = await self.canonSetProp(0xD1B0, 1) }        // trả hình về màn hình máy
        }
        DispatchQueue.main.async { self.liveImage = nil }
    }

    private func fetchLiveFrame() async -> UIImage? {
        switch vendor {
        case .canon:
            if !evfOn {
                _ = await canonSetProp(0xD1B3, 1)                  // EVFMode bật
                _ = await canonSetProp(0xD1B0, 2)                  // EVFOutputDevice = máy tính
                evfOn = true
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            let r = await ptp(0x9153, [0x0020_0000])              // GetViewFinderData
            guard r.code == 0x2001, let j = jpegSlice(r.data) else { return nil }
            return UIImage(data: j)
        case .sony:
            let r = await ptp(0x1009, [0xFFFF_C002])              // ảnh xem trước
            guard r.code == 0x2001, let j = jpegSlice(r.data) else { return nil }
            return UIImage(data: j)
        case .other:
            return nil
        }
    }

    // MARK: Lệnh PTP

    private func canonSetProp(_ prop: UInt32, _ value: UInt32) async -> PTPResult {
        var d = Data()
        put32(&d, 12); put32(&d, prop); put32(&d, value)
        return await ptp(0x9110, [], out: d)                       // SetDevicePropValueEx
    }

    private func sonySetProp(_ prop: UInt32, _ value: UInt16) async -> PTPResult {
        var d = Data()
        put16(&d, value)
        return await ptp(0x9205, [prop], out: d)                   // SetControlDeviceA
    }

    private func sonyControl(_ prop: UInt32, _ value: UInt16) async -> PTPResult {
        var d = Data()
        put16(&d, value)
        return await ptp(0x9207, [prop], out: d)                   // SetControlDeviceB (nút bấm ảo)
    }

    private func ptp(_ code: UInt16, _ params: [UInt32] = [], out: Data? = nil) async -> PTPResult {
        guard let cam = camera else { return PTPResult(code: -1, data: Data()) }
        var cmd = Data()
        put32(&cmd, UInt32(12 + 4 * params.count))
        put16(&cmd, 1)          // loại: lệnh
        put16(&cmd, code)
        put32(&cmd, 0)          // transaction id (hệ thống tự điền)
        for p in params { put32(&cmd, p) }

        let sel = NSSelectorFromString("requestSendPTPCommand:outData:completion:")
        guard cam.responds(to: sel) else { return PTPResult(code: -1, data: Data()) }
        typealias Done = @convention(block) (NSData?, NSData?, NSError?) -> Void
        typealias Fn = @convention(c) (AnyObject, Selector, NSData, NSData?, Done) -> Void
        let fn = unsafeBitCast(cam.method(for: sel), to: Fn.self)
        let command = cmd as NSData
        let outData = out.map { $0 as NSData }

        await gate.acquire()
        let result = await withCheckedContinuation { (c: CheckedContinuation<PTPResult, Never>) in
            let done: Done = { inData, response, err in
                let payload = (inData as Data?) ?? Data()
                if err != nil { c.resume(returning: PTPResult(code: -1, data: payload)); return }
                if let r = response as Data?, r.count >= 8 {
                    let s = r.startIndex
                    c.resume(returning: PTPResult(code: Int(r[s + 6]) | (Int(r[s + 7]) << 8), data: payload))
                } else {
                    c.resume(returning: PTPResult(code: 0, data: payload))
                }
            }
            fn(cam, sel, command, outData, done)
        }
        await gate.release()
        return result
    }
}

// MARK: - Đọc / ghi số little-endian, tìm ảnh JPEG trong dữ liệu

private func put32(_ d: inout Data, _ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
private func put16(_ d: inout Data, _ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }

private func u32(_ d: Data, _ i: Int) -> UInt32 {
    let s = d.startIndex + i
    return UInt32(d[s]) | (UInt32(d[s + 1]) << 8) | (UInt32(d[s + 2]) << 16) | (UInt32(d[s + 3]) << 24)
}

private func u16(_ d: Data, _ i: Int) -> UInt16 {
    let s = d.startIndex + i
    return UInt16(d[s]) | (UInt16(d[s + 1]) << 8)
}

// Lấy đoạn JPEG (FFD8 … FFD9) nằm trong gói dữ liệu xem trước
private func jpegSlice(_ d: Data) -> Data? {
    let bytes = [UInt8](d)
    guard bytes.count > 4 else { return nil }
    var start = -1
    for i in 0..<(bytes.count - 1) where bytes[i] == 0xFF && bytes[i + 1] == 0xD8 { start = i; break }
    guard start >= 0 else { return nil }
    var end = -1
    var i = bytes.count - 2
    while i > start {
        if bytes[i] == 0xFF && bytes[i + 1] == 0xD9 { end = i + 2; break }
        i -= 1
    }
    guard end > start else { return nil }
    return Data(bytes[start..<end])
}
