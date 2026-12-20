/*
 * Copyright © 2024-2026 Apple Inc. and the Pkl project authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *   https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

#if !defined(PKLS_DISCOVERY_H)
#define PKLS_DISCOVERY_H

#include "Defines.h"

PKLS_ASSUME_NONNULL_BEGIN

/// The type of callback that is called by `pkls_enumerateTypes()`.
///
/// - Parameters:
///   - typeMetadata: A type metadata pointer that can be bitcast to `Any.Type`.
///   - context: An arbitrary pointer passed by the caller to
///     `pkls_enumerateTypes()`.
typedef void (* PKLSTypeEnumerator)(void *typeMetadata, void *_Null_unspecified context);

/// Enumerate the non-generic Swift types in the current process that declare a
/// conformance to a protocol named `PklRegisteredType`.
///
/// - Parameters:
///   - body: A function to invoke. `context` is passed to it along with a
///     type metadata pointer (which can be bitcast to `Any.Type`.)
///   - context: An arbitrary pointer to pass to `body`.
///
/// Only the metadata of these types is realized. The protocol is matched by
/// name, so callers must check that each type conforms to the protocol they
/// expect. This function may enumerate the same type more than once; callers
/// are responsible for deduping type metadata pointers passed to `body`.
PKLS_EXTERN void pkls_enumerateTypes(PKLSTypeEnumerator body, void *_Null_unspecified context);

PKLS_ASSUME_NONNULL_END

#endif
