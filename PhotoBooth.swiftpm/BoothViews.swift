import SwiftUI

extension Color {
    init(hex: String) { self.init(uiColor: UIColor(hex: hex)) }
}

// MARK: - Khung chính

@MainActor
struct ContentView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store
    @EnvironmentObject var camera: CameraService
    @EnvironmentObject var tether: TetherService
    @EnvironmentObject var gallery: Gallery
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch app.screen {
            case .start: StartView()
            case .shoot: ShootView()
            case .review: ReviewView()
            case .gallery: GalleryView()
            }
            if app.flash {
                Color.white.ignoresSafeArea().allowsHitTesting(false)
            }
            if let b = app.busy {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                    HStack(spacing: 14) {
                        ProgressView().tint(.white)
                        Text(b).font(.title3.bold())
                    }
                    .padding(24)
                    .background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 18))
                }
            }
            if let t = app.toast {
                VStack {
                    Spacer()
                    Text(t)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 22).padding(.vertical, 14)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                        .padding(.bottom, 40).padding(.horizontal, 30)
                }
                .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .tint(Color(hex: store.cfg.accent))
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // Bàn phím / remote Bluetooth dạng bàn phím (clicker trình chiếu)
        .onKeyPress(keys: [.space, .return, .rightArrow, .downArrow, KeyEquivalent("b")]) { press in
            if press.key == KeyEquivalent("b") { app.startBoomerang() } else { app.trigger() }
            return .handled
        }
        .sheet(isPresented: $app.showPIN) {
            PINView().environmentObject(app).environmentObject(store)
        }
        .fullScreenCover(isPresented: $app.showSettings, onDismiss: { focused = true }) {
            SettingsView()
                .environmentObject(app).environmentObject(store).environmentObject(camera)
                .environmentObject(tether).environmentObject(gallery)
        }
        .onAppear {
            app.boot()
            focused = true
        }
    }
}

// MARK: - Màn hình chờ

@MainActor
struct StartView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store
    @EnvironmentObject var camera: CameraService
    @EnvironmentObject var tether: TetherService

    var body: some View {
        let acc = Color(hex: store.cfg.accent)
        ZStack {
            LivePreview(mirror: store.cfg.mirrorPreview, onTrigger: { app.trigger() })
                .blur(radius: 22)
                .overlay(Color.black.opacity(0.45))
                .ignoresSafeArea()
            RadialGradient(colors: [acc.opacity(0.45), .clear], center: .bottom, startRadius: 0, endRadius: 700)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 18) {
                if !store.cfg.subtitle.isEmpty {
                    Text(store.cfg.subtitle).font(.system(size: 28, weight: .semibold)).opacity(0.85)
                }
                Text(store.cfg.title.isEmpty ? "Photo Booth" : store.cfg.title)
                    .font(.system(size: 96, weight: .heavy))
                    .minimumScaleFactor(0.4)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                if let e = camera.error {
                    Button { app.applyCamera() } label: {
                        Text(e + "\nChạm để thử lại.")
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(14)
                            .background(Color.red.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 560)
                }
                Button { app.startPhoto() } label: {
                    Text("Chạm để\nchụp")
                        .font(.system(size: 30, weight: .heavy))
                        .multilineTextAlignment(.center)
                        .frame(width: 210, height: 210)
                        .background(acc, in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 12).padding(-12))
                        .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
                }
                .buttonStyle(.plain)
                .padding(.top, 24)
                if store.cfg.boomerang {
                    Button { app.startBoomerang() } label: {
                        Text("Quay Boomerang")
                            .font(.title3.weight(.semibold))
                            .padding(.horizontal, 28).padding(.vertical, 14)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Text(sourceLine)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }

            VStack {
                HStack {
                    Spacer()
                    Button { app.askSettings() } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.title2)
                            .padding(14)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .opacity(0.5)
                }
                Spacer()
            }
            .padding(20)
        }
    }

    private var sourceLine: String {
        var parts: [String] = []
        if store.cfg.camera == .usb { parts.append("Máy ảnh USB: \(tether.status)") }
        else {
            parts.append("Camera: \(camera.device?.localizedName ?? "—")")
            if store.cfg.still != .live { parts.append("Máy ảnh USB: \(tether.status)") }
        }
        parts.append("Nút âm lượng / remote chụp Bluetooth để bắt đầu")
        return parts.joined(separator: "  ·  ")
    }
}

// MARK: - Màn hình chụp

@MainActor
struct ShootView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store

    var body: some View {
        let acc = Color(hex: store.cfg.accent)
        VStack(spacing: 16) {
            HStack {
                Button { app.cancel() } label: {
                    Image(systemName: "xmark")
                        .font(.title2.bold())
                        .padding(14)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                Spacer()
                Text(app.shotLabel)
                    .font(.system(size: 24, weight: .heavy))
                    .padding(.horizontal, 22).padding(.vertical, 10)
                    .background(.black.opacity(0.5), in: Capsule())
                Spacer()
                Color.clear.frame(width: 52, height: 52)
            }

            LivePreview(mirror: store.cfg.mirrorPreview)
                .aspectRatio(app.previewAspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(acc, lineWidth: 4))
                .overlay {
                    if !app.countdown.isEmpty {
                        Text(app.countdown)
                            .font(.system(size: app.countdown.count > 2 ? 110 : 260, weight: .heavy))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 20)
                            .id(app.countdown)
                            .transition(.scale(scale: 1.6).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.35), value: app.countdown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if app.slotCount > 1 {
                HStack(spacing: 12) {
                    ForEach(0..<app.slotCount, id: \.self) { i in
                        ZStack {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(i < app.thumbs.count ? acc : .white.opacity(0.35),
                                              style: StrokeStyle(lineWidth: 2, dash: i < app.thumbs.count ? [] : [6]))
                            if i < app.thumbs.count {
                                Image(uiImage: app.thumbs[i])
                                    .resizable()
                                    .scaledToFill()
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                            }
                        }
                        .frame(width: 120, height: 120 / max(app.previewAspect, 0.1))
                        .clipped()
                    }
                }
            }
        }
        .padding(24)
    }
}

// MARK: - Màn hình kết quả

@MainActor
struct ReviewView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store
    @EnvironmentObject var gallery: Gallery

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let stack = wide ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 24))
            stack {
                media
                    .frame(maxWidth: wide ? geo.size.width * 0.56 : .infinity,
                           maxHeight: wide ? .infinity : geo.size.height * 0.55)
                side.frame(maxWidth: 460)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(28)
        }
        .background(Color(white: 0.07).ignoresSafeArea())
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { app.touchReview() })
    }

    @ViewBuilder private var media: some View {
        if let url = app.videoURL {
            LoopingVideo(url: url)
                .aspectRatio(1080.0 / 1510.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else if let img = app.result {
            Image(uiImage: img)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.6), radius: 30, y: 14)
        }
    }

    private var side: some View {
        let acc = Color(hex: store.cfg.accent)
        let isPhoto = app.kind == .photo
        return VStack(alignment: .leading, spacing: 18) {
            Text(isPhoto ? "Ảnh của bạn đây!" : "Boomerang của bạn đây!")
                .font(.system(size: 42, weight: .heavy))
                .minimumScaleFactor(0.6)
            if isPhoto && store.cfg.guestFilter {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(FilterKind.allCases) { f in
                        Button { app.setFilter(f) } label: {
                            Text(f.label)
                                .font(.callout.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(app.filter == f ? Color.white : Color.white.opacity(0.1), in: Capsule())
                                .foregroundStyle(app.filter == f ? Color.black : Color.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if isPhoto {
                big(store.cfg.autoPrint ? "In thêm bản" : "In ảnh", acc) { app.printResult() }
            }
            HStack(spacing: 10) {
                big("Lưu vào Ảnh", Color.white.opacity(0.12)) { if let it = app.item { app.saveToPhotos(it) } }
                if let it = app.item {
                    ShareLink(item: gallery.url(it)) {
                        label("Chia sẻ / AirDrop", Color.white.opacity(0.12), .white)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 10) {
                big("Chụp lại", Color.white.opacity(0.12)) { app.retake() }
                big("Xong", .white, .black) { app.goHome() }
            }
            if app.reviewLeft > 0 {
                Text("Tự quay lại màn hình chờ sau \(app.reviewLeft) giây")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private func label(_ t: String, _ bg: Color, _ fg: Color) -> some View {
        Text(t)
            .font(.title3.bold())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(bg, in: RoundedRectangle(cornerRadius: 16))
            .foregroundStyle(fg)
    }

    private func big(_ t: String, _ bg: Color, _ fg: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(t, bg, fg) }.buttonStyle(.plain)
    }
}

// MARK: - PIN

@MainActor
struct PINView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: Store
    @State private var buf = ""
    @State private var wrong = false

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "Huỷ", "0", "⌫"]

    var body: some View {
        VStack(spacing: 18) {
            Text("Nhập mã PIN").font(.title2.bold())
            Text(wrong ? "Sai mã" : String(repeating: "●", count: buf.count))
                .font(.title)
                .frame(height: 40)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(88), spacing: 12), count: 3), spacing: 12) {
                ForEach(keys, id: \.self) { k in
                    Button { tap(k) } label: {
                        Text(k)
                            .font(.title2.bold())
                            .frame(width: 88, height: 64)
                            .background(Color.gray.opacity(0.22), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(30)
        .presentationDetents([.large])
    }

    private func tap(_ k: String) {
        wrong = false
        switch k {
        case "Huỷ": app.showPIN = false; return
        case "⌫": if !buf.isEmpty { buf.removeLast() }
        default: buf += k
        }
        if buf == store.cfg.pin {
            app.showPIN = false
            Task {
                try? await Task.sleep(nanoseconds: 450_000_000)
                app.showSettings = true
            }
        } else if buf.count >= store.cfg.pin.count {
            buf = ""
            wrong = true
        }
    }
}
