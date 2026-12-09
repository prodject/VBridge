// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VBridgeMac",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "VBridgeMac", targets: ["VBridgeMac"])],
    dependencies: [.package(path: "../wireguard-apple")],
    targets: [.executableTarget(
        name: "VBridgeMac",
        dependencies: [.product(name: "WireGuardKit", package: "wireguard-apple"),
                       .product(name: "WireGuardKitGo", package: "wireguard-apple")],
        linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("WebKit"), .linkedFramework("Security")]
    )],
    swiftLanguageModes: [.v5]
)
