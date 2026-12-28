// swift-tools-version: 6.4

import PackageDescription

// A package of its own, so that nothing that uses NeedleTailIRC ever downloads the benchmark tool.
// Benchmarks/README.md says how to run it.
let package = Package(
    name: "Benchmarks",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "needletail-irc", path: ".."),
        .package(url: "https://github.com/ordo-one/benchmark.git", from: "1.47.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.101.3"),
        .package(url: "https://github.com/needletails/needletail-logger.git", from: "3.2.0"),
        .package(url: "https://github.com/needletails/needletail-algorithms.git", from: "2.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "IRCBenchmarks",
            dependencies: [
                .product(name: "NeedleTailIRC", package: "needletail-irc"),
                .product(name: "NeedleTailLogger", package: "needletail-logger"),
                .product(name: "NeedleTailAlgorithms", package: "needletail-algorithms"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "Benchmark", package: "benchmark"),
            ],
            path: "Benchmarks/IRCBenchmarks",
            plugins: [.plugin(name: "BenchmarkPlugin", package: "benchmark")]
        ),
    ]
)
