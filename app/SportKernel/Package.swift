// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SportKernel",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SportKernel", targets: ["SportKernel"]),
        .library(name: "SportAprilTag", targets: ["SportAprilTag"])
    ],
    targets: [
        // 算法内核：只依赖 Foundation，不接触相机、存储和界面。
        .target(name: "SportKernel"),
        // AprilTag 官方 C 库 v3.4.5（BSD-2），只收入 tag16h5 所需文件。
        .target(name: "CAprilTag", exclude: ["LICENSE.md"], cSettings: [.headerSearchPath(".")]),
        .target(name: "SportAprilTag", dependencies: ["CAprilTag", "SportKernel"]),
        .testTarget(name: "SportKernelTests", dependencies: ["SportKernel"]),
        .testTarget(name: "SportAprilTagTests", dependencies: ["SportAprilTag"])
    ]
)
