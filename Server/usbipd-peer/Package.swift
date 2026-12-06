// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "USBIPServerCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "USBIPDCore", targets: ["USBIPDCore"])],
    targets: [
        .target(name: "Common", path: "Sources/Common"),
        .target(
            name: "USBIPDCore",
            dependencies: ["Common"],
            path: "Sources/USBIPDCore",
            linkerSettings: [.linkedFramework("Security")]
        )
    ]
)
