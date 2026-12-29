// swift-tools-version: 6.0
import PackageDescription
import Foundation

var targets: [Target] = [
    .target(name: "Decisions"),
    .target(name: "BenchMetrics"),
    .executableTarget(name: "TypeTuneChecks", dependencies: ["Decisions", "BenchMetrics"], path: "Tests")
]

#if os(macOS)
let frameworkDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".runtime/build-apple/llama.xcframework/macos-arm64_x86_64").path
let findFramework: [SwiftSetting] = [.unsafeFlags(["-F", frameworkDir])]
let linkFramework: [LinkerSetting] = [
    .unsafeFlags(["-F", frameworkDir, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
    .linkedFramework("llama")
]

targets += [
    .target(name: "Inference", dependencies: ["Decisions"], swiftSettings: findFramework),
    .executableTarget(name: "ModelBench", dependencies: ["Decisions", "Inference", "BenchMetrics"],
                      swiftSettings: findFramework, linkerSettings: linkFramework),
    .target(name: "Workbench", dependencies: ["Decisions", "Inference"], swiftSettings: findFramework),
    .executableTarget(name: "WorkbenchChecks", dependencies: ["Workbench", "Decisions", "Inference"], path: "Checks/Workbench",
                      swiftSettings: findFramework, linkerSettings: linkFramework),
    .executableTarget(name: "TypeTuneApp", dependencies: ["Workbench", "Decisions"],
                      swiftSettings: findFramework + [.swiftLanguageMode(.v5)], linkerSettings: linkFramework)
]
// The driver of the live typing scenarios: symlinks to the app's KeyTap, KeystrokeWriter, BoundaryDecision and the field checks. It is tied to
// the author's Mac and is not part of the published tree.
let hasPipeline = FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Checks/Pipeline").path)
if hasPipeline {
    targets.append(.executableTarget(name: "TypeTunePipeline", dependencies: ["Decisions", "Workbench"], path: "Checks/Pipeline",
                                     swiftSettings: findFramework + [.swiftLanguageMode(.v5)], linkerSettings: linkFramework))
}
#endif
var products: [Product] = [.executable(name: "TypeTuneChecks", targets: ["TypeTuneChecks"])]
#if os(macOS)
products += [.executable(name: "ModelBench", targets: ["ModelBench"]),
             .executable(name: "WorkbenchChecks", targets: ["WorkbenchChecks"]),
             .executable(name: "TypeTune", targets: ["TypeTuneApp"])]
if hasPipeline { products.append(.executable(name: "TypeTunePipeline", targets: ["TypeTunePipeline"])) }
#endif
let package = Package(name: "TypeTune", platforms: [.macOS(.v14)], products: products, targets: targets)
