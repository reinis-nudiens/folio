// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Folio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Folio", targets: ["Folio"])],
    targets: [
        .target(name: "FolioCore"),
        .executableTarget(name: "Folio", dependencies: ["FolioCore"]),
        .testTarget(name: "FolioCoreTests", dependencies: ["FolioCore"])
    ],
    swiftLanguageModes: [.v5]
)
