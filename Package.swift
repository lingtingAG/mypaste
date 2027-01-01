// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyPaste",
    // 录屏用 SCRecordingOutput（macOS 15 起）；tools 5.9 没有 .v15 枚举，用字符串版本号
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "MyPaste", targets: ["MyPaste"]),
        .executable(name: "MyPasteSnapshots", targets: ["MyPasteSnapshots"]),
    ],
    targets: [
        .target(
            name: "MyPasteCore",
            path: "Sources/MyPasteCore",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("Vision"),
            ]
        ),
        .target(
            name: "MyPasteUI",
            dependencies: ["MyPasteCore"],
            path: "Sources/MyPasteUI",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .executableTarget(
            name: "MyPaste",
            dependencies: ["MyPasteUI"],
            path: "Sources/MyPaste"
        ),
        .executableTarget(
            name: "MyPasteSnapshots",
            dependencies: ["MyPasteUI", "MyPasteCore"],
            path: "Sources/MyPasteSnapshots"
        ),
        .testTarget(
            name: "MyPasteTests",
            dependencies: ["MyPasteCore"],
            path: "Tests/MyPasteTests"
        ),
        .testTarget(
            name: "MyPasteUITests",
            dependencies: ["MyPasteUI", "MyPasteCore"],
            path: "Tests/MyPasteUITests"
        ),
    ]
)
