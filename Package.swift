// swift-tools-version: 6.2
//===----------------------------------------------------------------------===//
// Copyright © 2024-2026 Apple Inc. and the Pkl project authors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

import PackageDescription

let package = Package(
    name: "pkl-swift",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
        .tvOS(.v16),
        .watchOS(.v9),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "PklMessagePack",
            targets: ["PklMessagePack"]
        ),
        .library(
            name: "PklSwift",
            targets: ["PklSwift"]
        ),
    ],
    traits: [
        .trait(
            name: "libpkl",
            description:
            "Make pkl-swift call into the libpkl C library, instead of spawning a child executable."
        ),
        .trait(
            name: "libpkl_shared",
            description:
            "Make pkl-swift link to the shared libpkl library.",
            enabledTraits: ["libpkl"]
        ),
        .trait(
            name: "libpkl_static",
            description: "Make pkl-swift link to the static libpkl library.",
            enabledTraits: ["libpkl"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-system", from: "1.7.0"),
        .package(url: "https://github.com/swiftlang/swift-subprocess", from: "1.0.0"),
        .package(url: "https://github.com/SwiftPackageIndex/SemanticVersion", from: "0.4.0"),
        // to enable `swift package generate-documentation --target PklSwift`
        .package(url: "https://github.com/swiftlang/swift-docc-plugin", from: "1.1.0"),
        // to enable `swift package plugin --allow-writing-to-package-directory swiftformat`
        .package(url: "https://github.com/nicklockwood/SwiftFormat", from: "0.55.0"),
    ],
    targets: [
        .target(
            name: "PklSwift",
            dependencies: [
                "PklMessagePack",
                "PklSwiftInternals",
                "SemanticVersion",
                .targetItem(name: "CLibPklShared", condition: .when(traits: ["libpkl_shared"])),
                .targetItem(name: "CLibPklStatic", condition: .when(traits: ["libpkl_static"])),
                .product(
                    name: "Subprocess", package: "swift-subprocess",
                    condition: .when(platforms: [
                        .macOS, .linux, .windows, .android, .custom("freebsd"),
                    ])
                ),
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
                .define("libpkl", .when(traits: ["libpkl"])),
            ],
        ),
        .target(
            name: "PklSwiftInternals",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .target(
            name: "PklMessagePack",
            dependencies: [
                .product(name: "SystemPackage", package: "swift-system"),
            ],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .systemLibrary(name: "CLibPklShared", pkgConfig: "libpkl"),
        .systemLibrary(name: "CLibPklStatic", pkgConfig: "libpkl-static"),
        .executableTarget(
            name: "test-external-reader",
            dependencies: ["PklSwift"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "PklSwiftTests",
            dependencies: [
                "PklSwift",
            ],
            exclude: [
                "Fixtures/Classes.pkl",
                "Fixtures/UnionTypes.pkl",
                "Fixtures/AnyType.pkl",
                "Fixtures/lib1.pkl",
                "Fixtures/ExtendedModule.pkl",
                "Fixtures/OpenModule.pkl",
                "Fixtures/Collections.pkl",
                "Fixtures/Collections2.pkl",
                "Fixtures/Poly.pkl",
                "Fixtures/ApiTypes.pkl",
                "Fixtures/ShadowedTypes.pkl",
                "Fixtures/UnusedClass.pkl",
                "Fixtures/Ref.pkl",
                "Fixtures/Urls.pkl",
                "Fixtures/Imports/UnusedClassDefs.pkl",
            ],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "PklMessagePackTests",
            dependencies: [
                "PklMessagePack",
            ],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
    ],
    swiftLanguageModes: [.v5, .v6],
    cxxLanguageStandard: .cxx20,
)
