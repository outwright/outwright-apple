// swift-tools-version: 6.2
// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

// The layers below are enforced by the package itself: a module can only import what its
// target lists as a dependency. Keep the graph as docs/architecture/apple-apps.md describes it.
// OutwrightClientFakes and OutwrightHandoverFakes are test support and are never dependencies of
// a product target.

import PackageDescription

let strict: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "Outwright",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "OutwrightUI", targets: ["OutwrightUI"]),
        .library(name: "OutwrightClient", targets: ["OutwrightClient"]),
        // The closed parts of the handover build on it.
        .library(name: "OutwrightHandover", targets: ["OutwrightHandover"]),
        // Gmail and Google Workspace with an app password, a provider every build lists.
        .library(name: "OutwrightGmail", targets: ["OutwrightGmail"]),
        // The app shells' logic: the phone's (its app and notification extension) and the Mac's.
        .library(name: "OutwrightPhone", targets: ["OutwrightPhone"]),
        .library(name: "OutwrightMacShell", targets: ["OutwrightMacShell"]),
        // The fakes, for the tests of a package that builds on this one.
        .library(name: "OutwrightClientFakes", targets: ["OutwrightClientFakes"]),
        .library(name: "OutwrightHandoverFakes", targets: ["OutwrightHandoverFakes"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        // The engine's protocol over a byte stream: how the app (and any Swift client) talks to the
        // Go engine, and the build's values the app and its extension read.
        .target(name: "OutwrightClient", swiftSettings: strict),
        // SwiftUI; reads and acts through the engine's protocol (OutwrightClient), never speaks a
        // mail protocol.
        .target(
            name: "OutwrightUI", dependencies: ["OutwrightClient", "OutwrightHandover"],
            // The licence texts of what the app is made of stay together under Licenses/, copied as
            // a folder; so do the help topics every build carries, under Help/.
            resources: [
                .process("Resources/Localizable.xcstrings"), .copy("Resources/Licenses"), .copy("Resources/Help"),
            ], swiftSettings: strict),
        // The handover: the frozen remnant of the Swift engine that reads its store, keychain items
        // and push registry once on an upgraded phone and writes them as a setup file for the engine.
        // No sync and no protocol; removed once every tester has upgraded.
        .target(
            name: "OutwrightHandover", dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.process("Resources")], swiftSettings: strict),
        // Gmail and Google Workspace as Add account offers them: an app password, the engine's servers.
        .target(
            name: "OutwrightGmail", dependencies: ["OutwrightUI"],
            resources: [.process("Resources/Localizable.xcstrings")], swiftSettings: strict),
        // The phone's shell: what the app and its notification extension do around the engine and
        // the screens (taps, push, background work, the engine's host and the platform's services
        // for it), with iOS's own APIs and the bound engine behind protocols the app implements.
        .target(
            name: "OutwrightPhone", dependencies: ["OutwrightClient", "OutwrightUI"],
            swiftSettings: strict),
        // The Mac app's shell: the daemon's launch, command-line access, Quit, the menus and windows.
        .target(
            name: "OutwrightMacShell", dependencies: ["OutwrightClient", "OutwrightUI"],
            resources: [.process("Resources/Localizable.xcstrings")], swiftSettings: strict),
        // Test support: an engine answering from a script and a fake HTTP server on loopback, never
        // a dependency of a product target.
        .target(name: "OutwrightClientFakes", dependencies: ["OutwrightClient"], swiftSettings: strict),
        // Test support: a keychain in memory for the handover's tests, never a dependency of a
        // product target.
        .target(name: "OutwrightHandoverFakes", dependencies: ["OutwrightHandover"], swiftSettings: strict),
        // Tests, one target per module.
        .testTarget(name: "OutwrightClientTests", dependencies: ["OutwrightClient", "OutwrightClientFakes"], swiftSettings: strict),
        .testTarget(
            name: "OutwrightHandoverTests",
            dependencies: [
                "OutwrightHandover", "OutwrightHandoverFakes", "OutwrightUI", "OutwrightClient", "OutwrightClientFakes",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: strict),
        .testTarget(
            name: "OutwrightPhoneTests",
            dependencies: ["OutwrightPhone", "OutwrightUI", "OutwrightClient", "OutwrightClientFakes"],
            swiftSettings: strict),
        .testTarget(
            name: "OutwrightMacShellTests",
            dependencies: ["OutwrightMacShell", "OutwrightUI", "OutwrightClient", "OutwrightClientFakes"],
            swiftSettings: strict),
        .testTarget(
            name: "OutwrightUITests",
            dependencies: ["OutwrightUI", "OutwrightClient", "OutwrightClientFakes", "OutwrightHandover"],
            swiftSettings: strict),
    ]
)
