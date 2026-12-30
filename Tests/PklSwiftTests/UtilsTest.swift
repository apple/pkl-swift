//===----------------------------------------------------------------------===//
// Copyright © 2024-2025 Apple Inc. and the Pkl project authors. All rights reserved.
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

import PklSwift
import XCTest

class UtilsTest: XCTestCase {
    private struct Value: DynamicallyEquatable {
        let id: Int
    }

    func testArrayEqualsWithNilElements() {
        XCTAssertTrue(arrayEquals(arr1: [nil, Value(id: 1)], arr2: [nil, Value(id: 1)]))
        XCTAssertFalse(arrayEquals(arr1: [nil], arr2: [Value(id: 1)]))
        XCTAssertFalse(arrayEquals(arr1: [Value(id: 1)], arr2: [nil]))
    }

    func testMapEqualsWithNilValues() {
        XCTAssertTrue(mapEquals(map1: ["a": nil], map2: ["a": nil]))
        XCTAssertFalse(mapEquals(map1: ["a": nil], map2: ["a": Value(id: 1)]))
        XCTAssertFalse(mapEquals(map1: ["a": Value(id: 1)], map2: ["a": nil]))
        XCTAssertFalse(mapEquals(map1: ["a": nil], map2: ["b": nil]))
    }
}
