import UIKit
import AVFoundation

@MainActor
func topView() -> UIView? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
    var vc = window?.rootViewController
    while let p = vc?.presentedViewController { vc = p }
    return vc?.view
}

// In AirPrint. Đã chọn máy in mặc định thì in thẳng, không hiện hộp thoại.
@MainActor
final class PrintManager: NSObject, UIPrintInteractionControllerDelegate {
    static let shared = PrintManager()

    func print(_ image: UIImage, shape: PrintShape, copies: Int, printerURL: String, completion: @escaping (String?) -> Void) {
        let sheet = Imaging.printSheet(image, shape: shape)
        let pic = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = "PhotoBooth"
        info.orientation = shape == .landscape ? .landscape : .portrait
        pic.printInfo = info
        pic.delegate = self
        pic.printingItems = Array(repeating: sheet, count: max(1, copies))
        let handler: UIPrintInteractionController.CompletionHandler = { _, completed, error in
            if let error { completion(error.localizedDescription) }
            else { completion(completed ? nil : "Đã huỷ in") }
        }
        if !printerURL.isEmpty, let url = URL(string: printerURL) {
            _ = pic.print(to: UIPrinter(url: url), completionHandler: handler)
        } else if let v = topView() {
            _ = pic.present(from: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1), in: v, animated: true, completionHandler: handler)
        }
    }

    // Ưu tiên khổ giấy 4×6 inch
    func printInteractionController(_ printInteractionController: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        UIPrintPaper.bestPaper(forPageSize: CGSize(width: 288, height: 432), withPapersFrom: paperList)
    }

    func pickPrinter(current: String, completion: @escaping (String, String) -> Void) {
        let initial = URL(string: current).map { UIPrinter(url: $0) }
        let picker = UIPrinterPickerController(initiallySelectedPrinter: current.isEmpty ? nil : initial)
        guard let v = topView() else { return }
        _ = picker.present(from: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1), in: v, animated: true) { p, selected, _ in
            if selected, let printer = p.selectedPrinter {
                completion(printer.url.absoluteString, printer.displayName)
            }
        }
    }
}

// Tiếng bíp đếm ngược (tự tạo, không cần file âm thanh)
final class Beeper {
    static let shared = Beeper()
    private var players: [Int: AVAudioPlayer] = [:]

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
    }

    func beep(_ hz: Int) {
        if players[hz] == nil {
            players[hz] = try? AVAudioPlayer(data: Beeper.tone(hz))
            players[hz]?.prepareToPlay()
        }
        players[hz]?.currentTime = 0
        players[hz]?.play()
    }

    static func tone(_ hz: Int) -> Data {
        let sr = 44100
        let n = Int(Double(sr) * 0.14)
        var pcm = Data(capacity: n * 2)
        for i in 0..<n {
            let t = Double(i) / Double(sr)
            let env = min(1, Double(i) / 200) * pow(1 - Double(i) / Double(n), 2)
            var s = Int16(sin(2 * Double.pi * Double(hz) * t) * env * 16000).littleEndian
            withUnsafeBytes(of: &s) { pcm.append(contentsOf: $0) }
        }
        var d = Data()
        func str(_ x: String) { d.append(x.data(using: .ascii)!) }
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
        str("RIFF"); u32(UInt32(36 + pcm.count)); str("WAVE")
        str("fmt "); u32(16); u16(1); u16(1); u32(UInt32(sr)); u32(UInt32(sr * 2)); u16(2); u16(16)
        str("data"); u32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }
}
