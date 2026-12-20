//===----------------------------------------------------------------------===//
// Copyright © 2026 Apple Inc. and the Pkl project authors. All rights reserved.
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

import PklSwiftInternals
import XCTest

@testable import PklSwift

private enum Namespace {
    struct Nested: PklRegisteredType {
        static let registeredIdentifier = "TypeRegistryTest#Nested"
    }
}

private struct ConformsInExtension: Decodable {}

extension ConformsInExtension: PklRegisteredType {
    static let registeredIdentifier = "TypeRegistryTest#ConformsInExtension"
}

class TypeRegistryTest: XCTestCase {
    func testDiscoveryOnlyRealizesRegisteredTypes() {
        var types: [Any.Type] = []
        withUnsafeMutablePointer(to: &types) { types in
            pkls_enumerateTypes({ type, context in
                context!.assumingMemoryBound(to: [Any.Type].self).pointee
                    .append(unsafeBitCast(type, to: Any.Type.self))
            }, types)
        }

        var identifiers: Set<String> = []
        for type in types {
            guard let registeredType = type as? any PklRegisteredType.Type else {
                return XCTFail("Realized the metadata of unrelated type \(type)")
            }
            identifiers.insert(registeredType.registeredIdentifier)
        }
        XCTAssertTrue(identifiers.isSuperset(of: [
            Project.registeredIdentifier,
            Project.RemoteDependency.registeredIdentifier,
            Project.Package.registeredIdentifier,
            ReferenceAccess.registeredIdentifier,
            Namespace.Nested.registeredIdentifier,
            ConformsInExtension.registeredIdentifier,
        ]))
    }
}
