import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import AVFoundation

enum Imaging {
    static let context = CIContext(options: [.cacheIntermediates: false])

    // MARK: Chuẩn hoá ảnh (xoay đúng chiều, giới hạn kích thước)

    static func normalize(_ img: UIImage, maxSide: CGFloat = 3200) -> UIImage {
        let px = CGSize(width: img.size.width * img.scale, height: img.size.height * img.scale)
        let s = min(1, maxSide / max(px.width, px.height, 1))
        if img.imageOrientation == .up, s >= 1, img.cgImage != nil { return img }
        let size = CGSize(width: (px.width * s).rounded(), height: (px.height * s).rounded())
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: Chuẩn bị từng ảnh chụp: lật gương + xoá phông

    static func prepareShot(_ img: UIImage, mirror: Bool, mode: BGMode, tol: Double,
                            background: UIImage?, accent: UIColor, accurate: Bool = true) -> UIImage {
        let n = normalize(img)
        guard mirror || mode != .none, let cg = n.cgImage else { return n }
        var ci = CIImage(cgImage: cg)
        let w = ci.extent.width
        if mirror {
            ci = ci.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: w, y: 0))
        }
        if mode != .none {
            let bgSource = background.flatMap { $0.cgImage }.map { CIImage(cgImage: $0) }
                ?? gradient(extent: ci.extent, accent: accent)
            ci = replaceBackground(ci, mode: mode, tol: tol, background: fit(bgSource, to: ci.extent), accurate: accurate)
        }
        let rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        guard let out = context.createCGImage(ci, from: rect) else { return n }
        return UIImage(cgImage: out)
    }

    static func gradient(extent: CGRect, accent: UIColor) -> CIImage {
        let f = CIFilter.linearGradient()
        f.point0 = CGPoint(x: extent.minX, y: extent.maxY)
        f.point1 = CGPoint(x: extent.maxX, y: extent.minY)
        f.color0 = CIColor(color: accent)
        f.color1 = CIColor(red: 0.1, green: 0.07, blue: 0.25)
        return (f.outputImage ?? CIImage(color: CIColor(color: accent))).cropped(to: extent)
    }

    // Phóng ảnh để phủ kín khung (giống "cover")
    static func fit(_ img: CIImage, to r: CGRect) -> CIImage {
        let e = img.extent
        guard e.width > 0, e.height > 0 else { return img }
        let s = max(r.width / e.width, r.height / e.height)
        let dx = r.minX + (r.width - e.width * s) / 2
        let dy = r.minY + (r.height - e.height * s) / 2
        return img
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .transformed(by: CGAffineTransform(translationX: dx, y: dy))
            .cropped(to: r)
    }

    static func replaceBackground(_ ci: CIImage, mode: BGMode, tol: Double, background: CIImage, accurate: Bool) -> CIImage {
        switch mode {
        case .none:
            return ci
        case .ai:
            let req = VNGeneratePersonSegmentationRequest()
            req.qualityLevel = accurate ? .accurate : .balanced
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
            do { try VNImageRequestHandler(ciImage: ci, options: [:]).perform([req]) } catch { return ci }
            guard let mask = req.results?.first?.pixelBuffer else { return ci }
            var m = CIImage(cvPixelBuffer: mask)
            m = m.transformed(by: CGAffineTransform(scaleX: ci.extent.width / m.extent.width,
                                                    y: ci.extent.height / m.extent.height))
                 .transformed(by: CGAffineTransform(translationX: ci.extent.minX, y: ci.extent.minY))
            let f = CIFilter.blendWithMask()
            f.inputImage = ci
            f.backgroundImage = background
            f.maskImage = m
            return f.outputImage?.cropped(to: ci.extent) ?? ci
        case .green, .blue:
            let key = CIFilter.colorCubeWithColorSpace()
            key.cubeDimension = 48
            key.cubeData = chromaCube(green: mode == .green, tol: tol)
            if let srgb = CGColorSpace(name: CGColorSpace.sRGB) { key.colorSpace = srgb }
            key.inputImage = ci
            let comp = CIFilter.sourceOverCompositing()
            comp.inputImage = key.outputImage
            comp.backgroundImage = background
            return comp.outputImage?.cropped(to: ci.extent) ?? ci
        }
    }

    private static var cubeCache: [String: Data] = [:]
    private static let cubeLock = NSLock()

    // Bảng màu 3D: làm trong suốt vùng xanh lá / xanh dương, khử ám xanh ở viền
    static func chromaCube(green: Bool, tol: Double) -> Data {
        let cacheKey = "\(green)-\(Int(tol * 100))"
        cubeLock.lock()
        defer { cubeLock.unlock() }
        if let d = cubeCache[cacheKey] { return d }
        let n = 48
        var a = [Float]()
        a.reserveCapacity(n * n * n * 4)
        let center: Float = green ? 120 : 225
        let width = Float(20 + tol * 45)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let rf = Float(r) / Float(n - 1), gf = Float(g) / Float(n - 1), bf = Float(b) / Float(n - 1)
                    let mx = max(rf, gf, bf), mn = min(rf, gf, bf), delta = mx - mn
                    var hue: Float = 0
                    if delta > 0 {
                        if mx == rf { hue = 60 * ((gf - bf) / delta).truncatingRemainder(dividingBy: 6) }
                        else if mx == gf { hue = 60 * ((bf - rf) / delta + 2) }
                        else { hue = 60 * ((rf - gf) / delta + 4) }
                    }
                    if hue < 0 { hue += 360 }
                    let sat: Float = mx == 0 ? 0 : delta / mx
                    var dist = abs(hue - center)
                    if dist > 180 { dist = 360 - dist }
                    var alpha: Float = 1
                    if sat > 0.22 && mx > 0.15 {
                        if dist < width { alpha = 0 }
                        else if dist < width + 18 { alpha = (dist - width) / 18 }
                    }
                    var gg = gf, bb = bf
                    if alpha > 0 && dist < width + 40 {
                        if green { gg = min(gf, max(rf, bf)) } else { bb = min(bf, max(rf, gf)) }
                    }
                    a.append(rf * alpha); a.append(gg * alpha); a.append(bb * alpha); a.append(alpha)
                }
            }
        }
        let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
        cubeCache[cacheKey] = d
        return d
    }

    // MARK: Bộ lọc

    static func filtered(_ img: UIImage, _ f: FilterKind) -> UIImage {
        guard f != .none, let cg = img.cgImage else { return img }
        let src = CIImage(cgImage: cg)
        let ext = src.extent

        func controls(_ i: CIImage, sat: Float = 1, con: Float = 1, bri: Float = 0) -> CIImage {
            let k = CIFilter.colorControls()
            k.inputImage = i; k.saturation = sat; k.contrast = con; k.brightness = bri
            return k.outputImage ?? i
        }
        func matrix(_ i: CIImage, r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1, bias: CIVector) -> CIImage {
            let m = CIFilter.colorMatrix()
            m.inputImage = i
            m.rVector = CIVector(x: r, y: 0, z: 0, w: 0)
            m.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
            m.bVector = CIVector(x: 0, y: 0, z: b, w: 0)
            m.aVector = CIVector(x: 0, y: 0, z: 0, w: a)
            m.biasVector = bias
            return m.outputImage ?? i
        }
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)

        var ci = src
        switch f {
        case .none:
            break
        case .vivid:
            ci = controls(src, sat: 1.35, con: 1.08)
        case .warm:
            ci = matrix(src, r: 1.07, g: 1.02, b: 0.88, bias: CIVector(x: 0.045, y: 0.015, z: 0, w: 0))
        case .cool:
            ci = matrix(src, r: 0.9, g: 1.0, b: 1.08, bias: CIVector(x: 0, y: 0.008, z: 0.04, w: 0))
        case .bw:
            ci = controls(src, sat: 0, con: 1.15)
        case .vintage:
            let s = CIFilter.sepiaTone()
            s.inputImage = src
            s.intensity = 0.85
            ci = controls(s.outputImage ?? src, sat: 0.9, con: 0.92, bri: 0.03)
        case .glam, .glamBW:
            let blur = src.clampedToExtent().applyingGaussianBlur(sigma: Double(ext.width) / 180).cropped(to: ext)
            let soft = matrix(blur, r: 1, g: 1, b: 1, a: 0.32, bias: zero)
            let comp = CIFilter.sourceOverCompositing()
            comp.inputImage = soft
            comp.backgroundImage = src
            ci = controls(comp.outputImage ?? src, sat: f == .glamBW ? 0 : 1.05, con: 1.05, bri: 0.04)
        }
        guard let out = context.createCGImage(ci.cropped(to: ext), from: ext) else { return img }
        return UIImage(cgImage: out)
    }

    // MARK: Ghép bản in

    static func compose(shots: [UIImage], layout: LayoutKind, filter: FilterKind, cfg: BoothConfig,
                        logo: UIImage?, overlay: UIImage?) -> UIImage {
        let spec = layout.spec
        let processed = shots.map { filtered($0, filter) }
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: spec.size, format: f).image { rc in
            UIColor(hex: cfg.footBg).setFill()
            rc.fill(CGRect(origin: .zero, size: spec.size))
            if !processed.isEmpty {
                for (i, r) in spec.slots.enumerated() {
                    drawFill(processed[i % processed.count], in: r, ctx: rc.cgContext)
                }
            }
            drawFooter(in: spec.foot, cfg: cfg, logo: logo)
            overlay?.draw(in: CGRect(origin: .zero, size: spec.size))
        }
    }

    static func drawFill(_ img: UIImage, in r: CGRect, ctx: CGContext) {
        guard img.size.width > 0, img.size.height > 0 else { return }
        let s = max(r.width / img.size.width, r.height / img.size.height)
        let w = img.size.width * s, h = img.size.height * s
        ctx.saveGState()
        ctx.clip(to: r)
        img.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
        ctx.restoreGState()
    }

    static func drawFooter(in fr: CGRect, cfg: BoothConfig, logo: UIImage?) {
        let ink = UIColor(hex: cfg.footInk)
        let df = DateFormatter()
        df.dateFormat = "dd/MM/yyyy"
        let date = cfg.showDate ? df.string(from: Date()) : ""

        func font(_ size: CGFloat, _ w: UIFont.Weight) -> UIFont { UIFont.systemFont(ofSize: size, weight: w) }
        func fitted(_ text: String, _ size: CGFloat, _ w: UIFont.Weight, _ maxW: CGFloat) -> UIFont {
            var s = size
            while s > 10 && (text as NSString).size(withAttributes: [.font: font(s, w)]).width > maxW { s -= 2 }
            return font(s, w)
        }
        func draw(_ text: String, _ f: UIFont, _ y: CGFloat, _ alpha: CGFloat) {
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: ink.withAlphaComponent(alpha)]
            let sz = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: fr.midX - sz.width / 2, y: y), withAttributes: attrs)
        }

        if fr.width / fr.height > 4 {
            // Chân ngang: logo bên trái, chữ ở giữa
            if let logo, logo.size.height > 0 {
                let lh = fr.height * 0.62
                let lw = min(fr.width * 0.22, lh * logo.size.width / logo.size.height)
                let h2 = lw * logo.size.height / logo.size.width
                logo.draw(in: CGRect(x: fr.minX + fr.height * 0.3, y: fr.midY - h2 / 2, width: lw, height: h2))
            }
            let line2 = [cfg.subtitle, date].filter { !$0.isEmpty }.joined(separator: "   •   ")
            let tf = fitted(cfg.title, fr.height * 0.34, .heavy, fr.width * 0.6)
            let sf = fitted(line2, fr.height * 0.17, .semibold, fr.width * 0.6)
            let th: CGFloat = cfg.title.isEmpty ? 0 : tf.lineHeight
            let sh: CGFloat = line2.isEmpty ? 0 : sf.lineHeight
            let gap: CGFloat = (th > 0 && sh > 0) ? fr.height * 0.03 : 0
            var y = fr.midY - (th + sh + gap) / 2
            if th > 0 { draw(cfg.title, tf, y, 1); y += th + gap }
            if sh > 0 { draw(line2, sf, y, 0.8) }
            return
        }

        // Chân dọc (dải ảnh, ảnh dọc): xếp chồng ở giữa
        let ts = min(fr.width * 0.11, fr.height * 0.22)
        let gap = fr.height * 0.035
        var heights: [CGFloat] = []
        var drawers: [(CGFloat) -> Void] = []
        if let logo, logo.size.height > 0 {
            let lh = fr.height * (cfg.title.isEmpty ? 0.55 : 0.32)
            let lw = min(fr.width * 0.7, lh * logo.size.width / logo.size.height)
            let h2 = lw * logo.size.height / logo.size.width
            heights.append(h2)
            drawers.append { y in logo.draw(in: CGRect(x: fr.midX - lw / 2, y: y, width: lw, height: h2)) }
        }
        if !cfg.title.isEmpty {
            let f = fitted(cfg.title, ts, .heavy, fr.width * 0.88)
            heights.append(f.lineHeight)
            drawers.append { y in draw(cfg.title, f, y, 1) }
        }
        if !cfg.subtitle.isEmpty {
            let f = fitted(cfg.subtitle, ts * 0.5, .semibold, fr.width * 0.88)
            heights.append(f.lineHeight)
            drawers.append { y in draw(cfg.subtitle, f, y, 1) }
        }
        if !date.isEmpty {
            let f = font(ts * 0.36, .regular)
            heights.append(f.lineHeight)
            drawers.append { y in draw(date, f, y, 0.7) }
        }
        let total = heights.reduce(0, +) + gap * CGFloat(max(0, heights.count - 1))
        var y = fr.midY - total / 2
        for i in heights.indices {
            drawers[i](y)
            y += heights[i] + gap
        }
    }

    // Dải 2×6 in 2 dải cạnh nhau trên tờ 4×6
    static func printSheet(_ img: UIImage, shape: PrintShape) -> UIImage {
        guard shape == .strip else { return img }
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1800), format: f).image { _ in
            img.draw(in: CGRect(x: 0, y: 0, width: 600, height: 1800))
            img.draw(in: CGRect(x: 600, y: 0, width: 600, height: 1800))
        }
    }

    // Ảnh mẫu để xem trước bố cục trong cài đặt
    static func sampleShots(aspect: CGFloat) -> [UIImage] {
        let colors: [UIColor] = [UIColor(hex: "#F6A6B2"), UIColor(hex: "#9ED0E6"), UIColor(hex: "#F5D491"), UIColor(hex: "#B9E3B0")]
        let size = CGSize(width: 600, height: (600 / aspect).rounded())
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return colors.map { c in
            UIGraphicsImageRenderer(size: size, format: f).image { rc in
                let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                   colors: [c.cgColor, UIColor(hex: "#3B2F4A").cgColor] as CFArray, locations: [0, 1])!
                rc.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
                UIColor.white.withAlphaComponent(0.85).setFill()
                let r = size.height * 0.16
                rc.cgContext.fillEllipse(in: CGRect(x: size.width / 2 - r, y: size.height * 0.42 - r, width: r * 2, height: r * 2))
                rc.cgContext.fillEllipse(in: CGRect(x: size.width / 2 - size.height * 0.3, y: size.height * 0.65,
                                                    width: size.height * 0.6, height: size.height * 0.6))
            }
        }
    }

    // MARK: Boomerang → video MP4

    static func boomerang(frames: [UIImage], cfg: BoothConfig, logo: UIImage?, filter: FilterKind) async throws -> URL {
        let W = 1080, PH = 1350
        let FH = (cfg.title.isEmpty && cfg.subtitle.isEmpty) ? 0 : 160
        let H = PH + FH
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H), format: fmt)
        let rendered: [CGImage] = frames.compactMap { frame in
            let p = filtered(frame, filter)
            return renderer.image { rc in
                UIColor(hex: cfg.footBg).setFill()
                rc.fill(CGRect(x: 0, y: 0, width: W, height: H))
                drawFill(p, in: CGRect(x: 0, y: 0, width: W, height: PH), ctx: rc.cgContext)
                if FH > 0 { drawFooter(in: CGRect(x: 0, y: PH, width: W, height: FH), cfg: cfg, logo: logo) }
            }.cgImage
        }
        guard rendered.count > 2 else { throw BoothError.noFrame }
        let seq: [CGImage] = rendered + Array(rendered.dropFirst().dropLast().reversed())

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("boom-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: W,
            AVVideoHeightKey: H
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: W,
            kCVPixelBufferHeightKey as String: H
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? BoothError.noFrame }
        writer.startSession(atSourceTime: .zero)

        var index: Int64 = 0
        for _ in 0..<3 {
            for cg in seq {
                while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
                guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? BoothError.noFrame }
                var pbOut: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                guard let pb = pbOut else { continue }
                CVPixelBufferLockBaseAddress(pb, [])
                if let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: W, height: H, bitsPerComponent: 8,
                                     bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                    c.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(value: index, timescale: 24))
                index += 1
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? BoothError.noFrame }
        return url
    }
}
