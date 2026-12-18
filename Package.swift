// swift-tools-version: 6.2
// 注意：本文件只服务于 Xcode（打开包、SwiftUI Previews）。
// 正式构建与 CI 走 build.sh / Scripts/package_app.sh 的 swiftc 直编，不依赖 SwiftPM。
// Build with SDK 26+ for native Glass. Keep the deployment target aligned with Info.plist.
import PackageDescription

let package = Package(
    name: "Phos",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Phos", targets: ["Phos"])
    ],
    targets: [
        .executableTarget(name: "Phos", path: "Sources/Phos",
                          swiftSettings: [.define("PHOS_NATIVE_GLASS")])
    ]
)
