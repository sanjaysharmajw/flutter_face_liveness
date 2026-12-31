// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "flutter_face_liveness",
    platforms: [
        .iOS("15.0"),
    ],
    products: [
        .library(name: "flutter-face-liveness", targets: ["flutter_face_liveness"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "flutter_face_liveness",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ],
            path: "Sources/flutter_face_liveness"
        )
    ]
)
