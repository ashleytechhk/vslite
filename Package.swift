// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VSLite",
    platforms: [.macOS(.v13)],
    dependencies: [.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", revision: "282c3c3a932b55c129628876b70f37d993af1615")],
    targets: [.executableTarget(name: "VSLite", dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")])]
)
