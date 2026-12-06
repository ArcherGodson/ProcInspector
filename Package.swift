// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcInspector",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CProcInspector",
            path: "Sources/CProcInspector"
        ),
        .target(
            name: "ProcInspectorCore",
            dependencies: ["CProcInspector"],
            path: "Sources/ProcInspectorCore"
        ),
        .executableTarget(
            name: "ProcInspectorApp",
            dependencies: ["ProcInspectorCore"],
            path: "Sources/ProcInspectorApp"
        ),
        .testTarget(
            name: "ProcInspectorCoreTests",
            dependencies: ["ProcInspectorCore"],
            path: "Tests/ProcInspectorCoreTests"
        ),
    ]
)
