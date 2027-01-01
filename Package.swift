// swift-tools-version: 6.0
import PackageDescription

// Each feature depends only on the shared domain. Keep the app and
// smoke-test dependencies in sync when adding a feature.
let features = [
    "MyteamNavigation", "MyteamChat", "MyteamEmployees", "MyteamExecution",
    "MyteamProjects", "MyteamOperations", "MyteamRoutines", "MyteamFixtures",
    "MyteamConversations", "MyteamMigration", "MyteamSkills", "MyteamDevices",
    "MyteamSettings", "MyteamStudio", "MyteamRadar", "MyteamDesktop", "MyteamResearch", "MyteamPlugins",
]
let workbench: [Target.Dependency] = [.target(name: "MyteamCore")] + features.map { .target(name: $0) }

let coreTargets: [Target] = [
    .target(name: "FreefallMac", swiftSettings: [.swiftLanguageMode(.v5)]),
    // Reads the files Codex has packed. Always optimised: there can be gigabytes of them.
    .target(name: "MyteamUnzst", cSettings: [.unsafeFlags(["-O2"])]),
    .target(name: "MyteamSQLite"),
    .target(name: "MyteamCore", dependencies: ["MyteamUnzst", "MyteamSQLite"]),
]
let featureTargets: [Target] = features.map { Target.target(name: $0, dependencies: ["MyteamCore"]) }
let executables: [Target] = [
    .executableTarget(name: "MyteamApp", dependencies: workbench + ["FreefallMac"], resources: [
        .copy("Resources/Freefall-LICENSE.txt"),
        .copy("Resources/LinuxDesktop"), .copy("Resources/Capabilities"), .copy("Resources/Plugins"), .copy("Resources/Motion"),
        .copy("Resources/role-art.png"), .copy("Resources/gengar.png"), .copy("Resources/chikorita.png"),
        .copy("Resources/pikachu.png"), .copy("Resources/charizard.png"),
        .copy("Resources/blastoise.png"), .copy("Resources/psyduck.png"), .copy("Resources/meowth.png")
    ]),
    .executableTarget(name: "MyteamMemory", dependencies: ["MyteamCore"]),
    .executableTarget(name: "MyteamSmokeTests", dependencies: workbench + ["MyteamSQLite"], path: "Tests/MyteamCoreTests"),
]

let package = Package(
    name: "Myteam",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Myteam", targets: ["MyteamApp"]), .executable(name: "myteam-memory", targets: ["MyteamMemory"])],
    targets: coreTargets + featureTargets + executables
)
