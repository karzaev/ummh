// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ummh",
    platforms: [.macOS("26.0")],
    products: [.executable(name: "ummh", targets: ["ummh"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.7", traits: []),
        .package(url: "https://github.com/Beingpax/Transcribe-cpp-swift.git",
                 revision: "c959ad39cf4e5a40bdcf56f1d53c7615f828b59d")
    ],
    targets: [
        .executableTarget(name: "ummh", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "TranscribeCpp", package: "Transcribe-cpp-swift")
        ]),
        .testTarget(name: "ummhTests", dependencies: ["ummh"])
    ],
    swiftLanguageModes: [.v5]
)
