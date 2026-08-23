// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SunlineCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v13),
    ],
    products: [
        .library(name: "SunlineCore", targets: ["SunlineCore"]),
    ],
    targets: [
        .target(
            name: "SunlineCore",
            resources: [
                .copy("Resources/airports.json")
            ]
        ),
        .testTarget(
            name: "SunlineCoreTests",
            dependencies: ["SunlineCore"],
            resources: [
                .copy("Fixtures/solar_reference.json"),
                .copy("Fixtures/geo_reference.json"),
                .copy("Fixtures/lx19_ewr_zrh.json"),
                .copy("Fixtures/land_110m.json"),
                .copy("Fixtures/lx19_ofp.postext.json"),
                .copy("Fixtures/lx19_ofp_raw_rows.json"),
                .copy("Fixtures/saved_flight_v1.json"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
