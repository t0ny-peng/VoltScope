// swift-tools-version: 5.10
import PackageDescription

#if arch(arm64)
let brew = "/opt/homebrew"
#else
let brew = "/usr/local"
#endif

let package = Package(
    name: "VoltScope", defaultLocalization: "zh-Hans", platforms: [.macOS("26.0")],
    targets: [
        .systemLibrary(name: "CUSB", providers: [.brew(["libusb"])]),
        .target(name: "MeterCore", dependencies: ["CUSB"], linkerSettings: [
            .unsafeFlags(["-L" + brew + "/opt/libusb/lib"]),
            .linkedLibrary("usb-1.0")
        ]),
        .executableTarget(name: "VoltScope", dependencies: ["MeterCore"], resources: [.process("Resources")]),
        .executableTarget(name: "MeterProbe", dependencies: ["MeterCore"]),
        .testTarget(name: "MeterCoreTests", dependencies: ["MeterCore"]),
        .testTarget(name: "VoltScopeTests", dependencies: ["VoltScope", "MeterCore"])
    ])
