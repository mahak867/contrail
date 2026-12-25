// swift-tools-version: 6.0
// Build Keepsky without Xcode (Linux, or Windows through WSL) using xtool: https://xtool.sh
// Run ./dev.sh from this folder. It copies the app's sources into Sources/ and runs `xtool dev`.
import PackageDescription

let package = Package(
    name: "Keepsky",
    defaultLocalization: "en",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "Keepsky", targets: ["Keepsky"]),
        .library(name: "KeepskyWidgets", targets: ["KeepskyWidgets"]),
    ],
    targets: [
        .target(name: "Keepsky", path: "Sources/Keepsky"),
        .target(name: "KeepskyWidgets", path: "Sources/KeepskyWidgets"),
    ],
    swiftLanguageModes: [.v5]
)
