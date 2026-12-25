// swift-tools-version: 6.0
import Foundation
import PackageDescription

// The heavy sums run in Rust when `engine/` has been built (tools/make-app.sh does it, or
// `cargo build --release` in there). Without it everything still works, in Swift and slower.
let library = Context.packageDirectory + "/engine/target/release/libmelt_engine.a"
let rust = FileManager.default.fileExists(atPath: library) && Context.environment["MELT_ENGINE"] != "off"
// changes with the library (see tools/make-app.sh), so that a new one is linked in again
let stamp = Context.environment["MELT_ENGINE_STAMP"] ?? "0"

// the same for the iPad (tools/engine-ipad.sh)
let pad: [Platform] = [.iOS, .macCatalyst]
let framework = "engine/target/MeltEngine.xcframework"
let rustOnPad = FileManager.default.fileExists(atPath: Context.packageDirectory + "/" + framework) && Context.environment["MELT_ENGINE"] != "off"

let with: [Platform] = (rust ? [.macOS] : []) + (rustOnPad ? pad : [])
let flag: [SwiftSetting] = with.isEmpty ? [] : [.define("MELT_ENGINE", .when(platforms: with))]

var targets: [Target] = [
    .target(
        name: "MeltCore",
        dependencies: (with.isEmpty ? [] : [.target(name: "CMeltEngine", condition: .when(platforms: with))])
            + (rustOnPad ? [.target(name: "MeltEngine", condition: .when(platforms: pad))] : []),
        swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-O"])] + flag),
    .executableTarget(name: "MeltApp", dependencies: ["MeltCore"], swiftSettings: [.swiftLanguageMode(.v5)] + flag),
    .executableTarget(name: "melt-check", dependencies: ["MeltCore"], swiftSettings: [.swiftLanguageMode(.v5)] + flag),
]
if !with.isEmpty {
    targets.append(.target(name: "CMeltEngine", cSettings: [.define("MELT_ENGINE_STAMP", to: stamp)],
                           linkerSettings: rust ? [.unsafeFlags([library], .when(platforms: [.macOS]))] : []))
}
if rustOnPad { targets.append(.binaryTarget(name: "MeltEngine", path: framework)) }

let package = Package(
    name: "MeltSwift",
    platforms: [.macOS(.v14), .iOS(.v17), .macCatalyst(.v17)],
    products: [
        .library(name: "MeltCore", targets: ["MeltCore"]),
        .executable(name: "Melt3D", targets: ["MeltApp"]),
        .executable(name: "melt-check", targets: ["melt-check"]),
    ],
    targets: targets
)
