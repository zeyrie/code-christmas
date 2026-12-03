// swift-tools-version: 6.4
//
//  Package.swift
//  SecretSantaServer
//
//  Created by Abilash S on 30/11/26.
//

import PackageDescription

/// Swift 6 language mode: complete strict concurrency checking, data races are compile errors.
/// Plus the three upcoming features the Hummingbird packages use. They are code-hygiene
/// rules with no change to runtime behaviour. Applied to every target.
let swiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    // A file must import every module whose members it uses (SE-0444).
    .enableUpcomingFeature("MemberImportVisibility"),
    // Existential types must be written `any P` (SE-0335).
    .enableUpcomingFeature("ExistentialAny"),
    // Imports are internal unless marked `public import` (SE-0409).
    .enableUpcomingFeature("InternalImportsByDefault"),
]

let package = Package(
    name: "SecretSantaServer",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "santa-server", targets: ["SantaServer"])
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/hummingbird-project/postgres-migrations.git", from: "1.1.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.33.0"),
        .package(url: "https://github.com/apple/swift-openapi-generator.git", from: "1.14.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime.git", from: "1.13.0"),
        .package(url: "https://github.com/swift-server/swift-openapi-hummingbird.git", from: "2.1.0"),
        .package(url: "https://github.com/apple/swift-configuration.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.14.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.86.0"),
        // Already in the graph through async-http-client; the SMTP client uses it directly.
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.29.0"),
        .package(url: "https://github.com/vapor/jwt-kit.git", from: "5.9.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.37.0"),
        // Background jobs (spec §9): a persistent queue in Postgres, with retries and delays.
        .package(url: "https://github.com/hummingbird-project/swift-jobs.git", from: "1.4.0"),
        .package(url: "https://github.com/hummingbird-project/swift-jobs-postgres.git", from: "1.5.0"),
        // Already in the graph through Hummingbird; the server runs its job services with it.
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
        // Test-only: reads api/openapi.yaml to check the server against the contract.
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0"),
    ],
    targets: [
        // Generated from api/openapi.yaml (symlinked into the target directory).
        .target(
            name: "SantaAPI",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")
            ],
            swiftSettings: swiftSettings,
            plugins: [
                .plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")
            ]
        ),
        // The draw: feasibility check, single-cycle draw, insert and repair (spec §6).
        // Pure Swift with no dependencies, so it is tested on its own.
        .target(
            name: "DrawEngine",
            swiftSettings: swiftSettings
        ),
        // Sending email over SMTP (STARTTLS or TLS, AUTH PLAIN or LOGIN). Self-contained, on
        // SwiftNIO and NIOSSL only, so it can become a package of its own.
        .target(
            name: "SMTPClient",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            swiftSettings: swiftSettings
        ),
        // Sending push notifications through APNs and FCM, with their token signing. Self-
        // contained, on AsyncHTTPClient and JWTKit only, so it can become a package of its own.
        .target(
            name: "PushClient",
            dependencies: [
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "JWTKit", package: "jwt-kit"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ],
            swiftSettings: swiftSettings
        ),
        // The application: configuration, routing, errors, database, migrations.
        .target(
            name: "SantaApp",
            dependencies: [
                "SantaAPI",
                "SMTPClient",
                "DrawEngine",
                "PushClient",
                .product(name: "Jobs", package: "swift-jobs"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "JobsPostgres", package: "swift-jobs-postgres"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "PostgresMigrations", package: "postgres-migrations"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIHummingbird", package: "swift-openapi-hummingbird"),
                .product(name: "Configuration", package: "swift-configuration"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "JWTKit", package: "jwt-kit"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
            ],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "SantaServer",
            dependencies: [
                "SantaApp",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Configuration", package: "swift-configuration"),
            ],
            swiftSettings: swiftSettings,
            linkerSettings: [
                // The static Linux build links musl, which gives new threads a 128 KiB stack
                // unless the binary asks for more; Swift's concurrency threads outgrow that,
                // and the server crashed at startup. Ask for 8 MiB, glibc's default. It's
                // address space, used only as needed.
                .unsafeFlags(["-Xlinker", "-z", "-Xlinker", "stack-size=8388608"], .when(platforms: [.linux])),
            ]
        ),
        .testTarget(
            name: "SantaAppTests",
            dependencies: [
                "SantaApp",
                "SantaAPI",
                "SMTPClient",
                "PushClient",
                .product(name: "Jobs", package: "swift-jobs"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "PostgresNIO", package: "postgres-nio"),
                .product(name: "Configuration", package: "swift-configuration"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "JWTKit", package: "jwt-kit"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "PostgresMigrations", package: "postgres-migrations"),
                .product(name: "Yams", package: "Yams"),
            ],
            // Read by path in tests, not bundled.
            exclude: ["Fixtures"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "PushClientTests",
            dependencies: [
                "PushClient",
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "JWTKit", package: "jwt-kit"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                .product(name: "NIOCore", package: "swift-nio"),
            ],
            // Read by path in tests, not bundled.
            exclude: ["Fixtures"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SMTPClientTests",
            dependencies: [
                "SMTPClient",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            // Read by path in tests, not bundled.
            exclude: ["Fixtures"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "DrawEngineTests",
            dependencies: ["DrawEngine"],
            swiftSettings: swiftSettings
        ),
    ]
)
