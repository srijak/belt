// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OnnxRuntime",
    platforms: [.iOS(.v17)],
    products: [.library(name: "OnnxRuntimeBindings", targets: ["OnnxRuntimeBindings"])],
    targets: [
        .target(
            name: "OnnxRuntimeBindings",
            dependencies: ["onnxruntime"],
            cxxSettings: [.define("SPM_BUILD")],
            linkerSettings: [.linkedLibrary("c++"), .linkedFramework("CoreML"), .linkedFramework("Foundation")]
        ),
        .binaryTarget(name: "onnxruntime", path: "onnxruntime.xcframework"),
    ],
    cxxLanguageStandard: .cxx17
)
