import SwiftUI
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Cài đặt

@MainActor
struct SettingsView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store
    @EnvironmentObject var camera: CameraService
    @EnvironmentObject var tether: TetherService
    @EnvironmentObject var gallery: Gallery

    @State private var sample: UIImage?
    @State private var logoItem: PhotosPickerItem?
    @State private var overlayItem: PhotosPickerItem?
    @State private var bgItem: PhotosPickerItem?
    @State private var importKind: AssetKind = .overlay
    @State private var showImporter = false

    var body: some View {
        NavigationStack {
            Form {
                eventSection
                cameraSection
                stillSection
                shootSection
                bgSection
                printSection
                otherSection
            }
            .navigationTitle("Cài đặt booth")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { app.showSettings = false }.bold()
                }
            }
        }
        .task(id: store.cfg) { await renderSample() }
        .onChange(of: store.cfg.camera) { app.applyCamera() }
        .onChange(of: store.cfg.externalID) { app.applyCamera() }
        .onChange(of: store.cfg.bgMode) { app.applyLive() }
        .onChange(of: store.cfg.keyTolerance) { app.applyLive() }
        .onChange(of: store.cfg.accent) { app.applyLive() }
        .onChange(of: store.cfg.still) { if store.cfg.still != .live { tether.start() } }
        .onChange(of: store.cfg.layout) { app.previewAspect = store.cfg.layout.spec.aspect }
        .onChange(of: logoItem) { load(logoItem, .logo) }
        .onChange(of: overlayItem) { load(overlayItem, .overlay) }
        .onChange(of: bgItem) { load(bgItem, .background) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.png, .jpeg, .image]) { result in
            guard case .success(let url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            if let d = try? Data(contentsOf: url), let img = UIImage(data: d) { setAsset(importKind, img) }
        }
    }

    // MARK: Các nhóm cài đặt

    private var eventSection: some View {
        Section {
            TextField("Tên sự kiện", text: $store.cfg.title)
            TextField("Dòng phụ (tên cô dâu chú rể, thương hiệu…)", text: $store.cfg.subtitle)
            Toggle("In ngày chụp", isOn: $store.cfg.showDate)
            Picker("Bố cục bản in", selection: $store.cfg.layout) {
                ForEach(LayoutKind.allCases) { Text($0.label).tag($0) }
            }
            ColorPicker("Màu nền bản in", selection: colorBinding(\.footBg), supportsOpacity: false)
            ColorPicker("Màu chữ bản in", selection: colorBinding(\.footInk), supportsOpacity: false)
            ColorPicker("Màu nhấn giao diện", selection: colorBinding(\.accent), supportsOpacity: false)
            assetRow("Logo", .logo, $logoItem)
            assetRow("Khung overlay", .overlay, $overlayItem)
            if let sample {
                Image(uiImage: sample)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 340)
                    .listRowBackground(Color.black)
            }
        } header: {
            Text("Sự kiện & bản in")
        } footer: {
            let s = store.cfg.layout.spec.size
            Text("Logo: PNG nền trong suốt. Khung overlay: PNG trong suốt đúng \(Int(s.width))×\(Int(s.height)) px cho bố cục này, chừa trống các ô ảnh. Ảnh trên là bản in mẫu.")
        }
    }

    private var cameraSection: some View {
        Section {
            Picker("Nguồn xem trước", selection: $store.cfg.camera) {
                ForEach(CameraSource.allCases) { Text($0.label).tag($0) }
            }
            if store.cfg.camera == .external {
                if camera.externals.isEmpty {
                    Text("Chưa thấy camera ngoài. Cắm capture card HDMI, webcam hoặc máy ảnh ở chế độ UVC/USB streaming vào cổng USB-C.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Thiết bị", selection: $store.cfg.externalID) {
                        Text("Tự chọn").tag("")
                        ForEach(camera.externals, id: \.uniqueID) { d in Text(d.localizedName).tag(d.uniqueID) }
                    }
                }
            }
            if store.cfg.camera == .usb {
                LabeledContent("Máy ảnh", value: tether.cameraName ?? "Chưa thấy")
                Text(tether.status).foregroundStyle(.secondary)
                Button("Kết nối lại máy ảnh") { tether.restart() }
            } else {
                LabeledContent("Đang dùng", value: camera.device?.localizedName ?? "—")
            }
            Toggle("Lật gương khi xem trước", isOn: $store.cfg.mirrorPreview)
            Toggle("Lật gương ảnh in", isOn: $store.cfg.mirrorOutput)
        } header: {
            Text("Camera xem trước")
        } footer: {
            Text("Máy ảnh qua cáp USB: xem trước trực tiếp và app tự bấm chụp, lấy ảnh JPEG gốc (Canon EOS DSLR/R, Sony Alpha như a7 III). Cách cài máy xem trong file hướng dẫn. iPad M1 cũng đọc được camera ngoài chuẩn UVC qua USB-C (iPadOS 17 trở lên). Với máy ảnh: dùng capture card HDMI (Elgato Cam Link, Ugreen…) cắm cổng HDMI của máy, hoặc máy có chế độ UVC (nhiều máy Sony, Canon, Nikon, Fujifilm đời mới). Có thể dùng hub USB-C để vừa cắm capture card vừa cắm cáp USB của máy ảnh.")
        }
    }

    private var stillSection: some View {
        Section {
            Picker("Ảnh dùng để in", selection: $store.cfg.still) {
                ForEach(StillSource.allCases) { Text($0.label).tag($0) }
            }
            if store.cfg.still != .live && store.cfg.camera != .usb {
                LabeledContent("Máy ảnh USB", value: tether.cameraName ?? "Chưa thấy")
                Text(tether.status).foregroundStyle(.secondary)
                Button("Kết nối lại máy ảnh") { tether.restart() }
            }
        } header: {
            Text("Ảnh gốc từ máy ảnh (USB)")
        } footer: {
            Text("Cắm cáp USB của máy ảnh vào iPad, đặt máy chụp JPEG (hoặc RAW+JPEG) và có thẻ nhớ. \"Chờ ảnh\": bấm nút chụp trên máy hoặc remote của máy, app tự lấy ảnh gốc về ghép. \"App bấm chụp\": thử nghiệm, dùng lệnh PTP (Canon EOS, Nikon…); nếu máy không nhận lệnh, hãy dùng \"Chờ ảnh\". Hình xem trước vẫn lấy từ nguồn ở mục Camera xem trước. Khi nguồn là \"Máy ảnh qua cáp USB\", lựa chọn \"Khung hình từ camera xem trước\" được hiểu là app tự bấm chụp và lấy ảnh gốc.")
        }
    }

    private var shootSection: some View {
        Section("Chụp") {
            Stepper("Đếm ngược ảnh đầu: \(store.cfg.countdownFirst) giây", value: $store.cfg.countdownFirst, in: 1...10)
            Stepper("Đếm ngược các ảnh sau: \(store.cfg.countdownNext) giây", value: $store.cfg.countdownNext, in: 1...10)
            Picker("Bộ lọc mặc định", selection: $store.cfg.filter) {
                ForEach(FilterKind.allCases) { Text($0.label).tag($0) }
            }
            Toggle("Cho khách đổi bộ lọc", isOn: $store.cfg.guestFilter)
            Toggle("Bật Boomerang", isOn: $store.cfg.boomerang)
            Toggle("Tiếng bíp đếm ngược", isOn: $store.cfg.sound)
        }
    }

    private var bgSection: some View {
        Section {
            Picker("Chế độ", selection: $store.cfg.bgMode) {
                ForEach(BGMode.allCases) { Text($0.label).tag($0) }
            }
            if store.cfg.bgMode == .green || store.cfg.bgMode == .blue {
                VStack(alignment: .leading) {
                    Text("Độ nhạy: \(Int(store.cfg.keyTolerance * 100))")
                    Slider(value: $store.cfg.keyTolerance, in: 0...1)
                }
            }
            assetRow("Ảnh nền thay thế", .background, $bgItem)
        } header: {
            Text("Xoá phông")
        } footer: {
            Text("AI tách người chạy ngay trên iPad, không cần phông. Phông xanh cho viền sắc hơn: tăng độ nhạy nếu còn sót xanh, giảm nếu ăn vào người.")
        }
    }

    private var printSection: some View {
        Section {
            Toggle("Tự in sau khi chụp", isOn: $store.cfg.autoPrint)
            Stepper("Số bản mỗi lần in: \(store.cfg.copies)", value: $store.cfg.copies, in: 1...10)
            Button(store.cfg.printerName.isEmpty ? "Chọn máy in mặc định (in thẳng, không hỏi)" : "Máy in: \(store.cfg.printerName)") {
                PrintManager.shared.pickPrinter(current: store.cfg.printerURL) { url, name in
                    store.cfg.printerURL = url
                    store.cfg.printerName = name
                }
            }
            if !store.cfg.printerURL.isEmpty {
                Button("Bỏ máy in mặc định (hiện hộp thoại khi in)", role: .destructive) {
                    store.cfg.printerURL = ""
                    store.cfg.printerName = ""
                }
            }
            Button((store.cfg.stripPrinterName ?? "").isEmpty ? "Máy in riêng cho dải 2×6 (không bắt buộc)" : "Máy in dải 2×6: \(store.cfg.stripPrinterName ?? "")") {
                PrintManager.shared.pickPrinter(current: store.cfg.stripPrinterURL ?? "") { url, name in
                    store.cfg.stripPrinterURL = url
                    store.cfg.stripPrinterName = name
                }
            }
            if !(store.cfg.stripPrinterURL ?? "").isEmpty {
                Button("Bỏ máy in dải 2×6", role: .destructive) {
                    store.cfg.stripPrinterURL = nil
                    store.cfg.stripPrinterName = nil
                }
            }
            Button("In thử bản mẫu") {
                if let sample { app.printImage(sample, layout: store.cfg.layout) }
            }
            Toggle("Tự lưu vào thư viện Ảnh", isOn: $store.cfg.autoSavePhotos)
            Stepper(store.cfg.reviewTimeout == 0 ? "Tự quay về màn hình chờ: tắt" : "Tự quay về màn hình chờ sau \(store.cfg.reviewTimeout) giây",
                    value: $store.cfg.reviewTimeout, in: 0...300, step: 15)
        } header: {
            Text("In & lưu")
        } footer: {
            Text("Dùng máy in hỗ trợ AirPrint (Canon SELPHY CP1500, HP, Epson…), cùng mạng Wi-Fi với iPad. Khi đã chọn máy in mặc định, app in thẳng ra giấy 4×6 mà không hiện hộp thoại. Máy in DNP (DS620A, DS-RX1HS, QW410, DS820A) cần bộ AirPrint như DNP WCM2 / WCM-Plus hoặc AirCast; bộ này hiện nhiều hàng in theo khổ: chọn hàng 4×6 làm máy in mặc định và hàng \"2x6x2\" làm máy in dải 2×6 để máy tự cắt đôi tờ in.")
        }
    }

    private var otherSection: some View {
        Section {
            TextField("PIN vào cài đặt (để trống = không khoá)", text: $store.cfg.pin)
                .keyboardType(.numberPad)
            Button("Mở thư viện ảnh (\(gallery.items.count))") {
                app.showSettings = false
                app.screen = .gallery
            }
        } header: {
            Text("Bảo vệ & thư viện")
        } footer: {
            Text("Khoá iPad cho khách: Cài đặt của iPad > Trợ năng > Truy cập được hướng dẫn, bật lên; mở PhotoBooth rồi bấm nút nguồn 3 lần.")
        }
    }

    // MARK: Tiện ích

    private func colorBinding(_ kp: WritableKeyPath<BoothConfig, String>) -> Binding<Color> {
        Binding(
            get: { Color(hex: store.cfg[keyPath: kp]) },
            set: { store.cfg[keyPath: kp] = UIColor($0).hex }
        )
    }

    private func assetRow(_ title: String, _ kind: AssetKind, _ item: Binding<PhotosPickerItem?>) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            if let img = store.assets[kind] {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 54, height: 54)
                    .background(Color.gray.opacity(0.3))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Button("Bỏ", role: .destructive) { setAsset(kind, nil) }
                    .buttonStyle(.borderless)
            }
            PhotosPicker("Từ Ảnh", selection: item, matching: .images)
                .buttonStyle(.borderless)
            Button("Từ Tệp") {
                importKind = kind
                showImporter = true
            }
            .buttonStyle(.borderless)
        }
    }

    private func load(_ it: PhotosPickerItem?, _ kind: AssetKind) {
        guard let it else { return }
        Task {
            if let d = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: d) {
                setAsset(kind, img)
            }
        }
    }

    private func setAsset(_ kind: AssetKind, _ img: UIImage?) {
        store.setAsset(kind, img)
        if kind == .background { app.applyLive() }
        Task { await renderSample() }
    }

    private func renderSample() async {
        try? await Task.sleep(nanoseconds: 300_000_000)
        if Task.isCancelled { return }
        let cfg = store.cfg
        let logo = store.assets[.logo], overlay = store.assets[.overlay]
        let img = await Task.detached(priority: .utility) {
            Imaging.compose(shots: Imaging.sampleShots(aspect: cfg.layout.spec.aspect), layout: cfg.layout,
                            filter: cfg.filter, cfg: cfg, logo: logo, overlay: overlay)
        }.value
        sample = img
    }
}

// MARK: - Thư viện

@MainActor
struct GalleryView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var gallery: Gallery
    @State private var selected: GalleryItem?
    @State private var confirmClear = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Thư viện (\(gallery.items.count))").font(.title2.bold())
                Spacer()
                ShareLink(items: gallery.items.map { gallery.url($0) }) {
                    Label("Xuất tất cả", systemImage: "square.and.arrow.up")
                }
                Button("Xoá tất cả", role: .destructive) { confirmClear = true }
                Button("Đóng") {
                    app.screen = .start
                    app.showSettings = true
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(20)
            Divider()
            if gallery.items.isEmpty {
                Spacer()
                Text("Chưa có ảnh nào.").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        ForEach(gallery.items) { it in
                            Thumb(url: gallery.url(it), isVideo: it.isVideo)
                                .onTapGesture { selected = it }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .background(Color(white: 0.07).ignoresSafeArea())
        .sheet(item: $selected) { it in
            GalleryDetail(item: it).environmentObject(app).environmentObject(gallery)
        }
        .confirmationDialog("Xoá toàn bộ ảnh trong app? Ảnh đã lưu vào thư viện Ảnh vẫn còn.",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Xoá tất cả", role: .destructive) { gallery.deleteAll() }
        }
    }
}

@MainActor
struct Thumb: View {
    let url: URL
    let isVideo: Bool
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let img { Image(uiImage: img).resizable().scaledToFit() }
            if isVideo {
                Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white.opacity(0.9))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: url) { img = await Thumb.load(url, isVideo) }
    }

    nonisolated static func load(_ url: URL, _ video: Bool) async -> UIImage? {
        if video {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 400, height: 400)
            if let r = try? await gen.image(at: .zero) { return UIImage(cgImage: r.image) }
            return nil
        }
        guard let full = UIImage(contentsOfFile: url.path) else { return nil }
        return await full.byPreparingThumbnail(ofSize: CGSize(width: 400, height: 400 * full.size.height / max(full.size.width, 1)))
    }
}

@MainActor
struct GalleryDetail: View {
    let item: GalleryItem
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var gallery: Gallery
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            if item.isVideo {
                LoopingVideo(url: gallery.url(item)).aspectRatio(1080.0 / 1510.0, contentMode: .fit)
            } else if let img = UIImage(contentsOfFile: gallery.url(item).path) {
                Image(uiImage: img).resizable().scaledToFit()
            }
            HStack(spacing: 12) {
                if !item.isVideo {
                    Button("In") {
                        if let img = UIImage(contentsOfFile: gallery.url(item).path) { app.printImage(img, layout: item.layout) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                ShareLink(item: gallery.url(item)) { Label("Chia sẻ", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
                Button("Lưu vào Ảnh") { app.saveToPhotos(item) }.buttonStyle(.bordered)
                Button("Xoá", role: .destructive) {
                    gallery.delete(item)
                    dismiss()
                }
                .buttonStyle(.bordered)
                Button("Đóng") { dismiss() }.buttonStyle(.bordered)
            }
        }
        .padding(24)
    }
}
