import SwiftUI
import UIKit

// MARK: - Lỗi

enum BoothError: LocalizedError {
    case noFrame
    case tether(String)

    var errorDescription: String? {
        switch self {
        case .noFrame: return "Chưa lấy được hình từ camera."
        case .tether(let s): return s
        }
    }
}

func documentsURL() -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
}

// MARK: - Bố cục bản in (300 dpi)

enum PrintShape { case landscape, portrait, strip }

struct LayoutSpec {
    let size: CGSize
    let slots: [CGRect]
    let foot: CGRect
    let shape: PrintShape
    var aspect: CGFloat { slots[0].width / slots[0].height }
}

enum LayoutKind: String, Codable, CaseIterable, Identifiable {
    case strip3, strip4, grid4, three, single, portrait
    var id: String { rawValue }

    var label: String {
        switch self {
        case .strip3: return "Dải 3 ảnh (2×6, in 2 dải/tờ 4×6)"
        case .strip4: return "Dải 4 ảnh (2×6, in 2 dải/tờ 4×6)"
        case .grid4: return "Lưới 4 ảnh (6×4 ngang)"
        case .three: return "1 lớn + 2 nhỏ (6×4 ngang)"
        case .single: return "1 ảnh (6×4 ngang)"
        case .portrait: return "1 ảnh dọc (4×6)"
        }
    }

    var spec: LayoutSpec {
        let m: CGFloat = 50, g: CGFloat = 24
        switch self {
        case .single:
            return LayoutSpec(size: CGSize(width: 1800, height: 1200),
                              slots: [CGRect(x: m, y: m, width: 1700, height: 950)],
                              foot: CGRect(x: 0, y: 1000, width: 1800, height: 200), shape: .landscape)
        case .portrait:
            return LayoutSpec(size: CGSize(width: 1200, height: 1800),
                              slots: [CGRect(x: m, y: m, width: 1100, height: 1420)],
                              foot: CGRect(x: 0, y: 1470, width: 1200, height: 330), shape: .portrait)
        case .grid4:
            let w = (1700 - g) / 2, h: CGFloat = 468
            return LayoutSpec(size: CGSize(width: 1800, height: 1200),
                              slots: [CGRect(x: m, y: m, width: w, height: h),
                                      CGRect(x: m + w + g, y: m, width: w, height: h),
                                      CGRect(x: m, y: m + h + g, width: w, height: h),
                                      CGRect(x: m + w + g, y: m + h + g, width: w, height: h)],
                              foot: CGRect(x: 0, y: 1010, width: 1800, height: 190), shape: .landscape)
        case .three:
            let ar: CGFloat = 1676 / 1428, bw = ar * 960, sw = ar * 468
            return LayoutSpec(size: CGSize(width: 1800, height: 1200),
                              slots: [CGRect(x: m, y: m, width: bw, height: 960),
                                      CGRect(x: m + bw + g, y: m, width: sw, height: 468),
                                      CGRect(x: m + bw + g, y: m + 468 + g, width: sw, height: 468)],
                              foot: CGRect(x: 0, y: 1010, width: 1800, height: 190), shape: .landscape)
        case .strip4:
            let h: CGFloat = 348
            return LayoutSpec(size: CGSize(width: 600, height: 1800),
                              slots: (0..<4).map { CGRect(x: 36, y: 36 + CGFloat($0) * (h + 24), width: 528, height: h) },
                              foot: CGRect(x: 0, y: 1500, width: 600, height: 300), shape: .strip)
        case .strip3:
            let h: CGFloat = 462
            return LayoutSpec(size: CGSize(width: 600, height: 1800),
                              slots: (0..<3).map { CGRect(x: 36, y: 36 + CGFloat($0) * (h + 24), width: 528, height: h) },
                              foot: CGRect(x: 0, y: 1470, width: 600, height: 330), shape: .strip)
        }
    }
}

// MARK: - Lựa chọn

enum FilterKind: String, Codable, CaseIterable, Identifiable {
    case none, vivid, warm, cool, bw, vintage, glam, glamBW
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Gốc"
        case .vivid: return "Rực rỡ"
        case .warm: return "Ấm áp"
        case .cool: return "Mát"
        case .bw: return "Đen trắng"
        case .vintage: return "Cổ điển"
        case .glam: return "Glam"
        case .glamBW: return "Glam đen trắng"
        }
    }
}

enum CameraSource: String, Codable, CaseIterable, Identifiable {
    case front, back, external, usb
    var id: String { rawValue }
    var label: String {
        switch self {
        case .front: return "Camera trước iPad"
        case .back: return "Camera sau iPad"
        case .external: return "Camera ngoài qua USB-C (UVC / capture card)"
        case .usb: return "Máy ảnh qua cáp USB (Canon EOS, Sony Alpha)"
        }
    }
}

enum StillSource: String, Codable, CaseIterable, Identifiable {
    case live, tetherTrigger, tetherWait
    var id: String { rawValue }
    var label: String {
        switch self {
        case .live: return "Khung hình từ camera xem trước"
        case .tetherTrigger: return "Máy ảnh USB: app bấm chụp (thử nghiệm)"
        case .tetherWait: return "Máy ảnh USB: chờ ảnh khi bấm nút/remote"
        }
    }
}

enum BGMode: String, Codable, CaseIterable, Identifiable {
    case none, ai, green, blue
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Không"
        case .ai: return "AI tự tách người (không cần phông)"
        case .green: return "Phông xanh lá"
        case .blue: return "Phông xanh dương"
        }
    }
}

// MARK: - Cấu hình

struct BoothConfig: Codable, Equatable {
    var title = "Happy Wedding"
    var subtitle = "Minh & Lan"
    var showDate = true
    var layout: LayoutKind = .strip3
    var footBg = "#FFFFFF"
    var footInk = "#1D1A1F"
    var accent = "#FF5A36"
    var camera: CameraSource = .front
    var externalID = ""
    var still: StillSource = .live
    var mirrorPreview = true
    var mirrorOutput = false
    var countdownFirst = 3
    var countdownNext = 3
    var filter: FilterKind = .none
    var guestFilter = true
    var boomerang = true
    var sound = true
    var bgMode: BGMode = .none
    var keyTolerance: Double = 0.4
    var autoPrint = false
    var copies = 1
    var printerURL = ""
    var printerName = ""
    // Máy in riêng cho dải 2×6 (ví dụ hàng in "2x6x2" của DNP để máy tự cắt đôi). Optional để đọc được cấu hình cũ.
    var stripPrinterURL: String?
    var stripPrinterName: String?
    var autoSavePhotos = false
    var reviewTimeout = 45
    var pin = "1234"
}

extension UIColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count != 6 { v = 0xFFFFFF }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func c(_ x: CGFloat) -> Int { Int((max(0, min(1, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}

// MARK: - Lưu cài đặt và ảnh phụ trợ

enum AssetKind: String, CaseIterable { case logo, overlay, background }

@MainActor
final class Store: ObservableObject {
    @Published var cfg: BoothConfig {
        didSet { if cfg != oldValue { persist() } }
    }
    @Published private(set) var assets: [AssetKind: UIImage] = [:]

    private static let key = "booth.config.v1"
    private let assetDir = documentsURL().appendingPathComponent("Assets", isDirectory: true)

    init() {
        if let d = UserDefaults.standard.data(forKey: Store.key),
           let c = try? JSONDecoder().decode(BoothConfig.self, from: d) {
            cfg = c
        } else {
            cfg = BoothConfig()
        }
        try? FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)
        for k in AssetKind.allCases {
            if let img = UIImage(contentsOfFile: assetDir.appendingPathComponent(k.rawValue + ".png").path) {
                assets[k] = img
            }
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(cfg) { UserDefaults.standard.set(d, forKey: Store.key) }
    }

    func setAsset(_ k: AssetKind, _ img: UIImage?) {
        let url = assetDir.appendingPathComponent(k.rawValue + ".png")
        if let img {
            let n = Imaging.normalize(img, maxSide: 2400)
            try? n.pngData()?.write(to: url)
            assets[k] = n
        } else {
            try? FileManager.default.removeItem(at: url)
            assets[k] = nil
        }
    }
}

// MARK: - Thư viện ảnh của sự kiện

struct GalleryItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var file: String
    var isVideo: Bool
    var layout: LayoutKind?
}

@MainActor
final class Gallery: ObservableObject {
    @Published private(set) var items: [GalleryItem] = []
    let dir = documentsURL().appendingPathComponent("Gallery", isDirectory: true)
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    init() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? Data(contentsOf: indexURL),
           let a = try? JSONDecoder().decode([GalleryItem].self, from: d) {
            items = a.filter { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.file).path) }
        }
    }

    func url(_ it: GalleryItem) -> URL { dir.appendingPathComponent(it.file) }

    func add(data: Data, ext: String, isVideo: Bool, layout: LayoutKind?) -> GalleryItem {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        var it = GalleryItem(file: "", isVideo: isVideo, layout: layout)
        it.file = "booth_\(f.string(from: it.date))_\(it.id.uuidString.prefix(4)).\(ext)"
        try? data.write(to: url(it))
        items.insert(it, at: 0)
        save()
        return it
    }

    func replace(_ it: GalleryItem, data: Data) {
        try? data.write(to: url(it))
        objectWillChange.send()
    }

    func delete(_ it: GalleryItem) {
        try? FileManager.default.removeItem(at: url(it))
        items.removeAll { $0.id == it.id }
        save()
    }

    func deleteAll() {
        for it in items { try? FileManager.default.removeItem(at: url(it)) }
        items = []
        save()
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: indexURL) }
    }
}
