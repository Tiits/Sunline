// swift-tools-version:6.0
import PackageDescription

// SunlineImport is the Apple-platforms-only PDF ingestion layer. It depends on
// SunlineCore for the pure positioned-text model and OFP parsing, and adds only
// the PDFKit-backed extraction (PDF -> positioned text). Keeping this in its own
// package is what lets SunlineCore stay pure Swift + Foundation and Linux-safe:
// no PDFKit ever crosses the boundary into the domain layer.
let package = Package(
    name: "SunlineImport",
    platforms: [
        .iOS(.v18),
        .macOS(.v13),
    ],
    products: [
        .library(name: "SunlineImport", targets: ["SunlineImport"]),
    ],
    dependencies: [
        .package(path: "../SunlineCore")
    ],
    targets: [
        .target(
            name: "SunlineImport",
            dependencies: ["SunlineCore"]
        ),
        .testTarget(
            name: "SunlineImportTests",
            dependencies: ["SunlineImport", "SunlineCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
