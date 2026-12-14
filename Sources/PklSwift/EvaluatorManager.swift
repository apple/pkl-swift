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

import Foundation
import PklMessagePack
import SemanticVersion

#if canImport(Subprocess)
import Subprocess

// Match the module swift-subprocess uses for `FilePath`
#if canImport(System)
import System
#else
import SystemPackage
#endif
#endif

#if os(Windows)
import WinSDK.System

let ENV_SEPARATOR = ";"
let PKL_EXEC_NAME = "pkl.exe"
#else
let ENV_SEPARATOR = ":"
let PKL_EXEC_NAME = "pkl"
#endif

/// Performs `action`, returns its result and then closes the manager.
///
/// - Parameter action: The action to perform
/// - Returns: The result of `action`
public func withEvaluatorManager<T: Sendable>(_ action: (EvaluatorManager) async throws -> T)
    async rethrows -> T {
    let manager: EvaluatorManager = .init()
    var closed = false
    do {
        let result = try await action(manager)
        await manager.close()
        closed = true
        return result
    } catch {
        if !closed {
            await manager.close()
        }
        throw error
    }
}

func getenv(_ key: String) -> String? {
    #if os(Windows)
    let key = key.lowercased()
    return ProcessInfo.processInfo.environment.first { (envKey: String, _: String) in
        key == envKey.lowercased()
    }?.value
    #else
    return ProcessInfo.processInfo.environment[key]
    #endif
}

/// Resolve the (CLI) command to invoke Pkl.
///
/// First, checks the `PKL_EXEC` environment variable. If that is not set, searches the `PATH` for a directory
/// containing `pkl`.
func getPklCommand() throws -> [String] {
    if let exec = getenv("PKL_EXEC") {
        return exec.components(separatedBy: " ")
    }
    guard let path = getenv("PATH") else {
        throw PklError("Unable to read PATH environment variable.")
    }
    for dir in path.components(separatedBy: ENV_SEPARATOR) {
        do {
            let contents = try FileManager.default.contentsOfDirectory(atPath: dir)
            if let pkl = contents.first(where: { $0 == PKL_EXEC_NAME }) {
                let file = NSString.path(withComponents: [dir, pkl])
                if FileManager.default.isExecutableFile(atPath: file) {
                    return [file]
                }
            }
        } catch {
            if error._domain == NSCocoaErrorDomain {
                continue
            }
            throw error
        }
    }
    throw PklError("Unable to find `pkl` command on PATH.")
}

/// Provides handlers for managing the lifecycles of Pkl evaluators.
///
/// If binding to Pkl as a child process, an evaluator manager represents a single child process.
/// If binding to Pkl as C library, an evaluator manager represents a thread.
///
/// If spawning multiple evaluators, it is much better to spawn them through the evaluator manager, rather than through
/// ``withEvaluator(_:)``.
/// This lessens the overhead of each new evaluator, and allows Pkl to cache and optimize evaluation.
public actor EvaluatorManager {
    /// The underlying transport for sending messages,
    var transport: MessageTransport

    /// The created evaluators, identified by their evaluator id.
    var evaluators: [Int64: Evaluator] = [:]

    /// Requests sent to Pkl
    var inFlightRequests: [Int64: CheckedContinuation<ServerResponseMessage, Error>] = [:]

    /// Unstructured Tasks spawned for handler callbacks (module/resource reads, etc.).
    var handlerTasks: [Task<Void, Never>] = []

    var isClosed: Bool = false

    var pklVersion: String?

    #if libpkl
    public init() {
        self.init(transport: NativeMessageTransport())
    }
    #else
    public init() {
        #if canImport(Subprocess)
        self.init(transport: ServerMessageTransport())
        #else
        fatalError("cannot spawn pkl cli on this platform")
        #endif
    }
    #endif

    // Used for testing only.
    init(transport: MessageTransport) {
        self.transport = transport
        Task {
            do {
                try await self.listenForIncomingMessages()
            } catch {
                await self.closeError(error: error)
            }
            // If the loop ended without throwing (e.g. the transport's
            // `running` flag went false before a read error was raised),
            // make sure we still fail any pending requests.  closeError is
            // idempotent — the isClosed guard makes this a no-op when
            // close() was already called.
            await self.closeError(
                error: PklError("pkl server process exited unexpectedly"))
        }
    }

    #if libpkl
    func getVersion() async throws -> String {
        try LibPklClient.getVersion()
    }
    #else
    /// Get the semantic version as a String of the Pkl interpreter being used.
    func getVersion() async throws -> String {
        #if canImport(Subprocess)
        if let pklVersion {
            return pklVersion
        }

        let pklCommand = try getPklCommand()
        let arguments = Array(pklCommand.dropFirst()) + ["--version"]
        debug("Spawning command \(pklCommand[0]) with arguments \(arguments)")
        let result = try await run(
            .path(FilePath(pklCommand[0])),
            arguments: Arguments(arguments),
            output: .string(limit: 4096)
        )
        let output = result.standardOutput.split(separator: " ")
        guard output.count > 2,
              output[0] == "Pkl" else {
            throw PklError("Could not get version from Pkl binary")
        }

        self.pklVersion = String(output[1])
        return self.pklVersion!
        #else
        throw PklError("cannot spawn pkl cli on this platform")
        #endif
    }
    #endif

    private func listenForIncomingMessages() async throws {
        for try await message in try self.transport.getMessages() {
            debug("EvaluatorManager got message \(message)")
            switch message {
            case let message as ServerResponseMessage:
                guard let handler = inFlightRequests.removeValue(forKey: message.requestId) else {
                    // No handler: ``closeError`` already resumed all in-flight continuations,
                    // or Pkl sent a late response for an already-cancelled request.
                    // Skip and keep processing — returning here would stop the message loop.
                    continue
                }
                handler.resume(returning: message)
            case let message as ReadModuleRequest:
                guard let evaluator = evaluators[message.evaluatorId] else {
                    throw PklBugError.invalidEvaluatorId(
                        "Received request for unknown evaluator id \(message.evaluatorId)")
                }
                self.handlerTasks.append(
                    Task {
                        do {
                            try await evaluator.handleReadModuleRequest(request: message)
                        } catch {
                            await self.closeError(error: error)
                        }
                    })
            case let message as ReadResourceRequest:
                guard let evaluator = evaluators[message.evaluatorId] else {
                    throw PklBugError.invalidEvaluatorId(
                        "Received request for unknown evaluator id \(message.evaluatorId)")
                }
                self.handlerTasks.append(
                    Task {
                        do {
                            try await evaluator.handleReadResourceRequest(request: message)
                        } catch {
                            await self.closeError(error: error)
                        }
                    })
            case let message as LogMessage:
                guard let evaluator = evaluators[message.evaluatorId] else {
                    throw PklBugError.invalidEvaluatorId(
                        "Received request for unknown evaluator id \(message.evaluatorId)")
                }
                evaluator.handleLog(request: message)
            case let message as ListModulesRequest:
                guard let evaluator = evaluators[message.evaluatorId] else {
                    throw PklBugError.invalidEvaluatorId(
                        "Received request for unknown evaluator id \(message.evaluatorId)")
                }
                self.handlerTasks.append(
                    Task {
                        do {
                            try await evaluator.handleListModulesRequest(request: message)
                        } catch {
                            await self.closeError(error: error)
                        }
                    })
            case let message as ListResourcesRequest:
                guard let evaluator = evaluators[message.evaluatorId] else {
                    throw PklBugError.invalidEvaluatorId(
                        "Received request for unknown evaluator id \(message.evaluatorId)")
                }
                self.handlerTasks.append(
                    Task {
                        do {
                            try await evaluator.handleListResourcesRequest(request: message)
                        } catch {
                            await self.closeError(error: error)
                        }
                    })
            default:
                throw PklBugError.unknownMessage("Got request for unknown message: \(message)")
            }
        }
    }

    /// Convenience method for calling ``withEvaluator(_:)`` with preconfigured evaluator options.
    public func withEvaluator<T: Sendable>(_ action: (Evaluator) async throws -> T) async throws
        -> T {
        try await self.withEvaluator(options: .preconfigured, action)
    }

    /// Constructs an evaluator with the provided options, and calls the action.
    ///
    /// After the action completes or throws, the evaluator is closed.
    ///
    /// - Parameters:
    ///   - options: The options used to configure the evaluator.
    ///   - action: The action to run with the evaluator.
    public func withEvaluator<T: Sendable>(
        options: EvaluatorOptions, _ action: (Evaluator) async throws -> T
    ) async throws -> T {
        let evaluator = try await newEvaluator(options: options)
        var closed = false
        do {
            let result = try await action(evaluator)
            try await evaluator.close()
            closed = true
            return result
        } catch {
            if !closed {
                try await evaluator.close()
            }
            throw error
        }
    }

    /// Convenience method for constructing a project evaluator with preconfigured base options.
    public func withProjectEvaluator<T: Sendable>(
        projectBaseURI: URL, _ action: (Evaluator) async throws -> T
    ) async throws -> T {
        try await self.withProjectEvaluator(
            projectBaseURI: projectBaseURI, options: .preconfigured, action
        )
    }

    /// Constructs an evaluator that is configured by the project within the project dir.
    ///
    /// `options` is the base set of evaluator options.
    ///  Any `evaluatorSettings` set within the PklProject file overwrites any fields set on `options`.
    ///
    /// After the action completes or throws, the evaluator is closed.
    ///
    /// - Parameters:
    ///   - projectBaseURI: The project base path that contains the PklProject file.
    ///   - options: The options used to configure the evaluator.
    ///   - action: The action to run with the evaluator.
    public func withProjectEvaluator<T: Sendable>(
        projectBaseURI: URL, options: EvaluatorOptions, _ action: (Evaluator) async throws -> T
    ) async throws -> T {
        let evaluator = try await newProjectEvaluator(
            projectBaseURI: projectBaseURI, options: options
        )
        var closed = false
        do {
            let result = try await action(evaluator)
            try await evaluator.close()
            closed = true
            return result
        } catch {
            if !closed {
                try await evaluator.close()
            }
            throw error
        }
    }

    /// Creates a new evaluator with the provided options.
    ///
    /// To create an evaluator that understands project dependencies, use
    /// ``newProjectEvaluator(projectBaseURI:options:)``.
    ///
    /// - Parameter options: The options used to configure the evaluator.
    public func newEvaluator(options: EvaluatorOptions) async throws -> Evaluator {
        if self.isClosed {
            throw PklError("The evaluator manager is closed")
        }
        let version = try await SemanticVersion(getVersion())!
        guard options.http == nil || version >= pklVersion0_26 else {
            throw PklError("http options are not supported on Pkl versions lower than 0.26")
        }
        guard
            (options.externalModuleReaders == nil && options.externalResourceReaders == nil)
            || version >= pklVersion0_27 else {
            throw PklError(
                "external reader options are not supported on Pkl versions lower than 0.27")
        }
        let req = options.toMessage()
        guard let response = try await ask(req) as? CreateEvaluatorResponse else {
            throw PklBugError.invalidMessageCode(
                "Received invalid response to create evaluator request")
        }
        if let error = response.error {
            throw PklError(error)
        }
        let id = response.evaluatorId!
        let evaluator = Evaluator(
            manager: self,
            evaluatorID: id,
            resourceReaders: options.resourceReaders ?? [],
            moduleReaders: options.moduleReaders ?? [],
            logger: options.logger
        )
        self.evaluators[id] = evaluator
        return evaluator
    }

    /// Creates a new evaluator that is configured from the provided project.
    ///
    /// `options` is the base set of evaluator options.
    //  Any `evaluatorSettings` set within the PklProject file overwrites any fields set on `options`.
    ///
    /// - Parameters:
    ///   - projectBaseURI: The project base path containing the `PklProject` file.
    ///   - options: The base options used to configure the evaluator.
    public func newProjectEvaluator(projectBaseURI: URL, options: EvaluatorOptions) async throws
        -> Evaluator {
        if self.isClosed {
            throw PklError("The evaluator manager is closed")
        }
        return try await self.withEvaluator(options: .preconfigured) { projectEvaluator in
            let project = try await projectEvaluator.evaluateOutputValue(
                source: .url(projectBaseURI.appendingPathComponent("PklProject")),
                asType: Project.self
            )
            let version = try await SemanticVersion(getVersion())
            let resolvedOptions =
                if version! < pklVersion0_32 {
                    options.withProjectLegacy(project)
                } else {
                    options.withProject(project)
                }
            return try await self.newEvaluator(options: resolvedOptions)
        }
    }

    func closeEvaluator(_ evaluatorId: Int64) async throws {
        try self.tell(CloseEvaluatorRequest(evaluatorId: evaluatorId))
    }

    private func closeError(error: Error) async {
        // Guard against re-entry: ``close()`` sets ``isClosed = true`` synchronously
        // before its first suspension point, so any subsequent handler Task that calls
        // ``closeError`` sees the flag and returns immediately, stopping the cascade.
        guard !self.isClosed else { return }
        let inFlightCount = self.inFlightRequests.count
        let evaluatorCount = self.evaluators.count
        debug(
            "closeError triggered: \(error) (in-flight: \(inFlightCount), evaluators: \(evaluatorCount))"
        )
        for (id, req) in self.inFlightRequests {
            self.inFlightRequests.removeValue(forKey: id)
            req.resume(throwing: error)
        }
        await self.close()
    }

    /// Closes the evaluator manager, and closes any evaluators that have spawned.
    ///
    /// Waits for in-flight handler Tasks to complete so their responses reach
    /// pkl before ``CloseEvaluatorRequest`` messages are sent.
    /// This prevents the race where a response arrives after the evaluator was
    /// closed (pkl treats that as a protocol error), while still ensuring pkl
    /// can clean up external-reader subprocesses via the close handshake.
    public func close() async {
        self.isClosed = true
        // Drain handler Tasks, including any new ones spawned while awaiting.
        while !self.handlerTasks.isEmpty {
            let tasks = self.handlerTasks
            self.handlerTasks.removeAll()
            for task in tasks {
                await task.value
            }
        }
        for evaluatorID in self.evaluators.keys {
            do {
                try self.tell(CloseEvaluatorRequest(evaluatorId: evaluatorID))
            } catch {
                debug("Warning: Failed to close evaluator \(evaluatorID): \(error)")
            }
        }
        self.evaluators.removeAll()
        try! self.transport.close()
    }

    private func doAsk(
        _ message: ClientRequestMessage,
        _ onResponse: CheckedContinuation<ServerResponseMessage, Error>
    ) throws {
        self.inFlightRequests[message.requestId] = onResponse
        try self.transport.send(message)
    }

    func ask(_ message: ClientRequestMessage) async throws -> ServerResponseMessage {
        try await withCheckedThrowingContinuation { continuation in
            var msg = message
            msg.requestId = Int64.random(in: Int64.min..<Int64.max)
            do {
                try self.doAsk(msg, continuation)
            } catch {
                self.inFlightRequests.removeValue(forKey: msg.requestId)?.resume(throwing: error)
            }
        }
    }

    func tell(_ message: ClientOneWayMessage) throws {
        try self.transport.send(message)
    }

    func tell(_ message: ClientResponseMessage) throws {
        try self.transport.send(message)
    }
}

public struct PklError: Error {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

enum PklBugError: Error {
    case invalidMessageCode(String)
    case invalidRequestId(String)
    case invalidEvaluatorId(String)
    case unknownMessage(String)
}

let pklVersion0_25 = SemanticVersion("0.25.0")!
let pklVersion0_26 = SemanticVersion("0.26.0")!
let pklVersion0_27 = SemanticVersion("0.27.0")!
let pklVersion0_27_2 = SemanticVersion("0.27.2")!
let pklVersion0_28 = SemanticVersion("0.28.0")!
let pklVersion0_29 = SemanticVersion("0.29.0")!
let pklVersion0_30 = SemanticVersion("0.30.0")!
let pklVersion0_31 = SemanticVersion("0.31.0")!
let pklVersion0_31_1 = SemanticVersion("0.31.1")!
let pklVersion0_32 = SemanticVersion("0.32.0")!
let pklVersion0_33 = SemanticVersion("0.33.0")!

let supportedPklVersions = [
    pklVersion0_25,
    pklVersion0_26,
    pklVersion0_27,
    pklVersion0_28,
    pklVersion0_29,
    pklVersion0_30,
    pklVersion0_31,
    pklVersion0_32,
    pklVersion0_33,
]
