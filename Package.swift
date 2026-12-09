// swift-tools-version:5.9
import PackageDescription

// SheetCore (the CSV and Excel engine) builds on Linux and Windows as well as macOS, so its tests can run on a
// cheap Linux runner. The Mac app itself is AppKit, so it only exists in the package on macOS.

#if os(Windows)
// Windows has no system zlib, so there the package builds zlib's own sources under the same module name.
let zlib: Target = .target(
    name: "CZlib",
    path: "Sources/CZlibWindows",
    exclude: ["LICENSE", "README.md"],
    cSettings: [.define("_CRT_SECURE_NO_DEPRECATE"), .define("_CRT_NONSTDC_NO_DEPRECATE")]
)
#else
let zlib: Target = .systemLibrary(
    name: "CZlib",
    path: "Sources/CZlib",
    providers: [.apt(["zlib1g-dev"])]
)
#endif

var targets: [Target] = [
    zlib,
    .target(name: "SheetCore", dependencies: ["CZlib"], path: "Sources/SheetCore"),
    .testTarget(name: "SheetCoreTests", dependencies: ["SheetCore"], path: "Tests/SheetCoreTests"),
    // What an AI agent can do to a spreadsheet file, and the MCP server that offers it. No AppKit either, so it
    // builds and is tested on Linux. The MCP server is a program of its own.
    .target(name: "SheetAgent", dependencies: ["SheetCore"], path: "Sources/SheetAgent"),
    .executableTarget(name: "lean-sheets-mcp", dependencies: ["SheetAgent"], path: "Sources/lean-sheets-mcp"),
    .testTarget(name: "SheetAgentTests", dependencies: ["SheetAgent", "SheetCore"], path: "Tests/SheetAgentTests"),
    // The engine for apps written in other languages (the Windows app, in C#): open documents with their undo,
    // and JSON requests on them, behind a C interface. Built as LeanSheetsCore.dll on Windows.
    .target(name: "SheetBridge", dependencies: ["SheetCore", "SheetAgent"], path: "Sources/SheetBridge"),
    .testTarget(name: "SheetBridgeTests", dependencies: ["SheetBridge", "SheetAgent", "SheetCore"], path: "Tests/SheetBridgeTests"),
]

#if os(macOS)
// The app's built-in assistant runs the same tools as the MCP server, on the workbook that's open.
targets.append(.executableTarget(name: "LeanSheets", dependencies: ["SheetCore", "SheetAgent"], path: "Sources/LeanSheets"))
// The app's own tests drive a document, its window and its grid the way a person would (type, cut, paste, undo).
// They need AppKit, so they run on a Mac with `swift test` and aren't part of the Linux job.
targets.append(.testTarget(name: "LeanSheetsTests", dependencies: ["LeanSheets", "SheetCore", "SheetAgent"], path: "Tests/LeanSheetsTests"))
#endif

let package = Package(
    name: "LeanSheets",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "lean-sheets-mcp", targets: ["lean-sheets-mcp"]),
        .library(name: "LeanSheetsCore", type: .dynamic, targets: ["SheetBridge"]),
    ],
    targets: targets
)
