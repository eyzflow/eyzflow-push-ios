// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EYZFlowPush",
    platforms: [
        .iOS(.v15),
        // Only so `swift build` and `swift test` run on a Mac: EYZFlowPushCore
        // is plain Foundation. The other two targets are for iOS.
        .macOS(.v12),
    ],
    products: [
        .library(name: "EYZFlowPush", targets: ["EYZFlowPush"]),
        .library(name: "EYZFlowPushCore", targets: ["EYZFlowPushCore"]),
        .library(name: "EYZFlowPushNotificationService", targets: ["EYZFlowPushNotificationService"]),
    ],
    dependencies: [
        // Firebase Cloud Messaging, for the FCM token. 11.x builds with Swift
        // 5.9; 12.x needs a newer Swift and is picked when your Xcode has it.
        .package(url: "https://github.com/firebase/firebase-ios-sdk", "11.0.0"..<"13.0.0"),
    ],
    targets: [
        .target(name: "EYZFlowPushCore"),
        .target(
            name: "EYZFlowPush",
            dependencies: [
                "EYZFlowPushCore",
                .product(
                    name: "FirebaseCore",
                    package: "firebase-ios-sdk",
                    condition: .when(platforms: [.iOS])
                ),
                .product(
                    name: "FirebaseMessaging",
                    package: "firebase-ios-sdk",
                    condition: .when(platforms: [.iOS])
                ),
            ]
        ),
        .target(
            name: "EYZFlowPushNotificationService",
            dependencies: ["EYZFlowPushCore"]
        ),
        .testTarget(
            name: "EYZFlowPushCoreTests",
            dependencies: ["EYZFlowPushCore"]
        ),
    ]
)
