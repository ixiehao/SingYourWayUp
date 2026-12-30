// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SingYourWayUp",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SingYourWayUp", targets: ["SingYourWayUp"])],
    targets: [
        .target(name: "SingYourWayUpCore", resources: [.copy("Resources/Cantonese.tsv")],
                swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]),
        .executableTarget(name: "SingYourWayUp", dependencies: ["SingYourWayUpCore"]),
        .testTarget(name: "SingYourWayUpCoreTests", dependencies: ["SingYourWayUpCore", "SingYourWayUp"])
    ]
)
