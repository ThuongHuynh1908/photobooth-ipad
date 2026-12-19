// swift-tools-version: 5.9

// Dự án ứng dụng (App Playground): mở được bằng Swift Playgrounds trên iPad
// hoặc Xcode 15+ trên Mac.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "PhotoBooth",
    platforms: [
        .iOS("17.0")
    ],
    products: [
        .iOSApplication(
            name: "PhotoBooth",
            targets: ["AppModule"],
            bundleIdentifier: "vn.photobooth.ipad",
            teamIdentifier: "",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .placeholder(icon: .camera),
            accentColor: .presetColor(.orange),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ],
            capabilities: [
                .camera(purposeString: "PhotoBooth dùng camera để chụp ảnh khách."),
                .photoLibraryAdd(purposeString: "PhotoBooth lưu ảnh và video boomerang vào thư viện Ảnh."),
                .photoLibrary(purposeString: "PhotoBooth đọc ảnh từ máy ảnh kết nối qua USB.")
            ],
            appCategory: .photography
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ],
    swiftLanguageVersions: [.v5]
)
