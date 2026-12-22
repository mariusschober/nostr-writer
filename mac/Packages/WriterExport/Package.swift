// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
// See WriterFoundation: CryptoKit's API on Linux, where the core is also tested.
let hashingPackages: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")]
let hashing: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
#else
let hashingPackages: [Package.Dependency] = []
let hashing: [Target.Dependency] = []
#endif

let package = Package(
    name: "WriterExport", platforms: [.macOS(.v14)],
    products: [.library(name: "WriterExport", targets: ["WriterExport"])],
    dependencies: [
        .package(path: "../WriterFoundation"),
        .package(url: "https://github.com/swiftlang/swift-markdown.git", revision: "7d9a5ce307528578dfa777d505496bd5f544ad94"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", revision: "22787ffb59de99e5dc1fbfe80b19c97a904ad48d"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", revision: "924936d0427cb25a61169739a7660230bffa6ea6")
    ] + hashingPackages,
    targets: [
        .target(name: "WriterExport", dependencies: ["WriterFoundation", .product(name: "Markdown", package: "swift-markdown"),
                                                     .product(name: "cmark-gfm", package: "swift-cmark"),
                                                     .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
                                                     .product(name: "ZIPFoundation", package: "ZIPFoundation")] + hashing),
        .testTarget(name: "WriterExportTests", dependencies: ["WriterExport", .product(name: "ZIPFoundation", package: "ZIPFoundation")])
    ],
    swiftLanguageModes: [.v6]
)
