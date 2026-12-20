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

import PklMessagePack
import PklSwiftInternals

/// Marker protocol that all generated Pkl types should conform to.
///
/// It is used by the TypeRegistry to find the types at runtime, and dynamically form a registry of all known pkl types.
/// Only types that declare the conformance themselves are found. A subclass that inherits it must be registered with
/// ``registerPklTypes(_:)``.
public protocol PklRegisteredType: Decodable, Sendable, CodingKeyRepresentable {
    static var registeredIdentifier: String { get }
}

extension PklRegisteredType {
    public var codingKey: any CodingKey {
        PklCodingKey(string: "<obj:\(Self.self)>")
    }

    public init?(codingKey: some CodingKey) {
        fatalError("cannot initialize \(Self.self) from CodingKey")
    }
}

/// This type registry
struct TypeRegistry {
    typealias DecoderInitializer<T> = (_PklDecoder) throws -> T
    typealias AnyDecoderInitializer = (_PklDecoder) throws -> Any
    struct RegistryEntry {
        let type: Any.Type
        let initializer: AnyDecoderInitializer
    }

    private var mappings: [String: RegistryEntry] = [:]

    init() {}

    mutating func register<T>(identifier: String, _ decode: @escaping @Sendable (_PklDecoder) throws -> T) {
        self.mappings[identifier] = .init(
            type: T.self,
            initializer: { decoder in
                try decode(decoder) as Any
            }
        )
    }

    func has(identifier: String) -> Bool {
        self.mappings[identifier] != nil
    }

    func decode<T>(value: MessagePackValue, identifiedBy identifier: String, as _: T.Type) throws -> T {
        guard let entry = mappings[identifier] else {
            throw TypeRegistryError.unknownIdentifier(identifier)
        }
        let decoder = try _PklDecoder(value: value)
        let instance = try entry.initializer(decoder)

        guard let wellTyped = instance as? T else {
            throw TypeRegistryError.unexpectedType(type(of: instance), expected: T.self)
        }

        return wellTyped
    }

    enum TypeRegistryError: Error {
        case unknownIdentifier(String)
        case unexpectedType(Any.Type, expected: Any.Type)
    }
}

extension TypeRegistry {
    // TODO: this will need some performance work to make it faster, but we can do this after we have functionality complete
    // MUST be called while holding the TypeRegistry.shared lock
    static func _initializeShared() -> TypeRegistry {
        precondition(TypeRegistry._shared == nil, "Can only initialize the registry once")
        TypeRegistry._shared = TypeRegistry()

        pkls_enumerateTypes(
            /* typeEnumerator: */ { type, _ in
                if let type = unsafeBitCast(type, to: Any.Type.self) as? any PklRegisteredType.Type {
                    var registry = TypeRegistry._shared!
                    registry.register(identifier: type.registeredIdentifier) { decoder in
                        try type.init(from: decoder)
                    }
                    TypeRegistry._shared = registry
                }
            }, /* context: */ nil
        )

        return TypeRegistry._shared! // definitely initialized by now
    }
}

extension TypeRegistry {
    static let _sharedLock: PklLock = .init()
    nonisolated(unsafe) static var _shared: TypeRegistry?

    public static func get() -> TypeRegistry {
        self._sharedLock.withLock {
            if let _shared {
                return _shared
            } else {
                // first time we're accessing so we need to initialize it
                return TypeRegistry._initializeShared()
            }
        }
    }

    static func _registerTypes(_ types: [any PklRegisteredType.Type]) {
        self._sharedLock.withLock {
            precondition(
                self._shared == nil,
                "registerPklTypes(_:) must be called before any Pkl modules are loaded"
            )
            var registry = TypeRegistry()
            for t in types {
                registry.register(identifier: t.registeredIdentifier) { decoder in
                    try t.init(from: decoder)
                }
            }
            self._shared = registry
        }
    }
}

/// Explicitly registers a set of ``PklRegisteredType`` conformers, bypassing
/// the automatic type discovery.
///
/// The default type discovery reads the protocol conformance records of every
/// image loaded into the process to find ``PklRegisteredType`` conformers. In
/// large binaries, this can add latency to the first Pkl module load.
///
/// Call this once, before any `loadFrom` call:
///
/// ```swift
/// registerPklTypes([
///     MyModule.ModuleImpl.self,
///     AnotherModule.Module.self,
/// ])
/// ```
///
/// - Parameter types: All ``PklRegisteredType`` conformers your app will decode.
///   Any Pkl type not included here will result in a decoding error if encountered.
/// - Precondition: Must be called before any Pkl module is loaded.
public func registerPklTypes(_ types: [any PklRegisteredType.Type]) {
    TypeRegistry._registerTypes(types)
}
