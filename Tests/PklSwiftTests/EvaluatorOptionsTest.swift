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

@testable import PklMessagePack
@testable import PklSwift
import XCTest

class EvaluatorOptionsTest: XCTestCase {
    private struct Decoded: Decodable {
        let timeoutSeconds: Int64?
    }

    private func encodedTimeout(_ timeout: Swift.Duration?) throws -> Int64? {
        let writer = BufferWriter()
        try MessagePackEncoder(writer: writer).encode(EvaluatorOptions(timeout: timeout).toMessage())
        return try MessagePackDecoder(reader: BufferReader(writer.bytes)).decode(as: Decoded.self).timeoutSeconds
    }

    func testTimeoutIsSentInSeconds() throws {
        XCTAssertEqual(try self.encodedTimeout(.seconds(5)), 5)
        XCTAssertNil(try self.encodedTimeout(nil))
    }

    func testTimeoutIsRoundedUp() throws {
        XCTAssertEqual(try self.encodedTimeout(.milliseconds(500)), 1)
        XCTAssertEqual(try self.encodedTimeout(.milliseconds(1500)), 2)
    }
}
