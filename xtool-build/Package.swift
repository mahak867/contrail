// swift-tools-version: 6.0
// Build Contrail without Xcode (Linux, or Windows through WSL) using xtool: https://xtool.sh
// Run ./dev.sh from this folder. It copies the app's sources into Sources/ and runs `xtool dev`.
import PackageDescription

let package = Package(
    name: "Contrail",
    defaultLocalization: "en",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "Contrail", targets: ["Contrail"]),
        .library(name: "ContrailWidgets", targets: ["ContrailWidgets"]),
    ],
    targets: [
        .target(name: "Contrail", path: "Sources/Contrail"),
        .target(name: "ContrailWidgets", path: "Sources/ContrailWidgets"),
    ],
    swiftLanguageModes: [.v5]
)
