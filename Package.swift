// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StitchWindow",
    platforms: [.macOS(.v13)],
    targets: [
        // 不依赖界面的逻辑，便于单元测试。
        .target(name: "StitchWindowCore"),
        .executableTarget(name: "StitchWindow", dependencies: ["StitchWindowCore"]),
        .testTarget(name: "StitchWindowCoreTests", dependencies: ["StitchWindowCore"])
    ]
)
