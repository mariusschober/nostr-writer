// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
// See WriterFoundation. The history and the versions are also tested on Linux; what needs
// the Mac's file coordination, bookmarks, Keychain or images is left out there.
let hashingPackages: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")]
let hashing: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto")]
let macOnly = ["CoordinatedSourceFiles", "DocumentCatalog", "DocumentStore", "KeychainRecoveryKey", "LibraryFolders", "ManagedAssets", "RecoveryBootstrap", "RecoveryCoordinator", "ScopedSourceFiles", "TextImport"].map { $0 + ".swift" }
let macOnlyTests = ["CoordinatedSourceFilesTests", "DocumentCatalogTests", "DurabilityAndBoundsTests", "DurabilityFileIntegrationTests", "KeychainRecoveryKeyTests", "LibraryFoldersTests", "ManagedAssetsTests", "RecoveryBootstrapTests", "RecoveryCoordinatorTests", "SchemaRetentionFaultTests", "ScopedSourceFilesTests", "StorageCoreTests", "EncryptionTests", "TextImportTests"].map { $0 + ".swift" }
#else
let hashingPackages: [Package.Dependency] = []
let hashing: [Target.Dependency] = []
let macOnly: [String] = [], macOnlyTests: [String] = []
#endif

let package = Package(
    name: "WriterStorage", platforms: [.macOS(.v14)],
    products: [.library(name: "WriterStorage", targets: ["WriterStorage"])],
    dependencies: [
        .package(path: "../WriterFoundation")
    ] + hashingPackages,
    targets: [
        // Narrow system-library shim so the core can use the platform SQLite
        // library directly. No third-party dependency is introduced.
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .target(name: "WriterStorage", dependencies: ["WriterFoundation", "CSQLite"] + hashing, exclude: macOnly),
        .testTarget(
            name: "WriterStorageTests",
            dependencies: ["WriterStorage", "WriterFoundation", "CSQLite"] + hashing,
            exclude: macOnlyTests
        )
    ],
    swiftLanguageModes: [.v6]
)
