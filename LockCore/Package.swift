// swift-tools-version:5.9
import PackageDescription

// Seule dépendance : libsodium, via le module C « Clibsodium » de swift-sodium.
// On fige un commit précis : la dernière version publiée (0.9.1, 2020) embarque
// libsodium 1.0.18, qui ne fournit pas HKDF. Ce commit embarque libsodium 1.0.22.
// Sur macOS, Clibsodium est une bibliothèque statique précompilée (xcframework).
let package = Package(
    name: "LockCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LockCore", targets: ["LockCore"]),
        .executable(name: "lock", targets: ["LockCLI"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/jedisct1/swift-sodium.git",
            revision: "19d6edbb70bce36891993518cd399a043153007a"
        ),
    ],
    targets: [
        .target(
            name: "LockCore",
            dependencies: [.product(name: "Clibsodium", package: "swift-sodium")]
        ),
        .executableTarget(
            name: "LockCLI",
            dependencies: ["LockCore"]
        ),
        .testTarget(
            name: "LockCoreTests",
            dependencies: ["LockCore"]
        ),
    ]
)
