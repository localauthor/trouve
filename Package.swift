// swift-tools-version:6.0
// This file tells the Swift tools how to build the app.
// You normally never need to change it.
import PackageDescription

let package = Package(
    name: "Trouve",
    platforms: [.macOS(.v14)],
    targets: [
        // The index and the search language, shared by the app and trouve-search,
        // so both find (and rank) the same files.
        .target(
            name: "TrouveCore",
            path: "Sources/TrouveCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")   // the SQLite database that comes with macOS
            ]
        ),
        .executableTarget(
            name: "Trouve",
            dependencies: ["TrouveCore"],
            path: "Sources/Trouve",
            // The app is checked with Swift 6's full data-race safety.
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Command-line search used by emacs/consult-trouve.el.
        .executableTarget(
            name: "trouve-search",
            dependencies: ["TrouveCore"],
            path: "Sources/trouve-search"
        ),
        // Swift Testing (run with `swift test`).
        .testTarget(
            name: "TrouveCoreTests",
            dependencies: ["TrouveCore"],
            path: "Tests/TrouveCoreTests"
        )
    ],
    // The library, trouve-search and the tests stay in Swift 5 mode for now.
    swiftLanguageModes: [.v5]
)
