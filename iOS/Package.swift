// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Clayfaces",
    platforms: [.iOS(.v26)],
    products: [.library(name: "Clayfaces", targets: ["Clayfaces"])],
    targets: [.target(name: "Clayfaces", resources: [.process("Resources")], swiftSettings: [.defaultIsolation(MainActor.self)])]
)
