#if os(macOS)
import Foundation
import Darwin

private func providerBadFileDescriptorContext(_ error: Error, operation: String) -> Error {
    let underlying = error as NSError
    guard underlying.domain == NSPOSIXErrorDomain, underlying.code == EBADF else { return error }
    return ResourceError.rejected("\(operation):bad_file_descriptor")
}

private func providerDescriptorIsOpen(_ descriptor: Int32) -> Bool {
    fcntl(descriptor, F_GETFD) != -1
}

private func providerOpenDescriptorCount() -> Int {
    var count = 0
    for descriptor in 0..<65_536 where providerDescriptorIsOpen(Int32(descriptor)) {
        count += 1
    }
    return count
}

private func providerNoFileLimit() -> String {
    var limit = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return "unavailable" }
    return String(limit.rlim_cur)
}

private struct ResourcePayloadReceipt: Decodable {
    let logicalPath: String
    let sourceFile: String
    let sourceSHA256: String
    let payloadBase64: String

    enum CodingKeys: String, CodingKey {
        case logicalPath = "logical_path"
        case sourceFile = "source_file"
        case sourceSHA256 = "sha256"
        case payloadBase64 = "payload_base64"
    }
}

private final class ResourceProviderPipeOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Data, Error>?

    func capture(_ handle: FileHandle, maximumBytes: Int, processIdentifier: Int32) {
        do {
            var data = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                guard chunk.count <= maximumBytes - data.count else {
                    let remaining = max(0, maximumBytes - data.count)
                    if remaining > 0 { data.append(chunk.prefix(remaining)) }
                    kill(processIdentifier, SIGKILL)
                    store(.failure(ResourceError.rejected("resource_provider_output_limit")))
                    return
                }
                data.append(chunk)
            }
            store(.success(data))
        } catch {
            store(.failure(providerBadFileDescriptorContext(error, operation: "resource_provider_pipe_read")))
        }
    }

    func take() throws -> Data {
        lock.lock()
        let value = result
        lock.unlock()
        guard let value else { throw ResourceError.rejected("resource_provider_output_missing") }
        return try value.get()
    }

    private func store(_ value: Result<Data, Error>) {
        lock.lock()
        result = value
        lock.unlock()
    }
}

private final class ResourceProviderPayloadCache: @unchecked Sendable {
    static let shared = ResourceProviderPayloadCache()
    private let lock = NSLock()
    private var entries: [String: Data] = [:]
    private var totalBytes = 0
    private let maximumBytes = 128 * 1024 * 1024

    func data(for key: String) -> Data? {
        lock.lock()
        let value = entries[key]
        lock.unlock()
        return value
    }

    func insert(_ data: Data, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard entries[key] == nil, data.count <= maximumBytes - totalBytes else { return }
        entries[key] = data
        totalBytes += data.count
    }
}

package struct LocalResourceProvider: Sendable {
    let executable: URL
    let cache: [String: ScriptModuleReference]
    let environment: [String: String]?
    let memoryPayloads: Bool
    private static let payloadCache = ResourceProviderPayloadCache.shared

    private static func maximumPayloadBytes(for sourceFile: String) -> Int {
        switch (sourceFile as NSString).pathExtension.lowercased() {
        case "ogv": return ScriptMovieHeader.standaloneVideoByteLimit
        case "b": return 32 * 1024 * 1024
        default: return 16 * 1024 * 1024
        }
    }

    private static func maximumPayloadOutputBytes(for payloadBytes: Int) -> Int {
        ((payloadBytes + 2) / 3) * 4 + 64 * 1024
    }

    package init(executable: URL, cache: [String: ScriptModuleReference] = [:],
                 environment: [String: String]? = nil, memoryPayloads: Bool = false) {
        self.executable = executable
        self.cache = cache
        self.environment = environment
        self.memoryPayloads = memoryPayloads
    }

    private func emitReceipt(_ reference: ScriptModuleReference) throws -> ScriptModuleReference {
        let receipt = try JSONEncoder().encode(reference)
        FileHandle.standardError.write(Data("supplied_resource=".utf8) + receipt + Data([10]))
        return reference
    }

    package func load(_ logical: String) throws -> ScriptModuleReference {
        let key = try ScriptModuleCatalog.key(logical).sha256Hex
        if let reference = cache[key] { return try emitReceipt(reference) }
        return try run(memoryPayloads ? [key, "--reference-only"] : [key])
    }

    package func materialize(_ reference: ScriptModuleReference, in directory: SafeDirectory) throws {
        if (try? directory.withFile(reference.sourceFile) { _, _ in true }) == true { return }
        let key = Data(reference.sourceFile.utf8).sha256Hex
        guard try run([key, reference.sourceSHA256]) == reference else {
            throw ResourceError.rejected("resource_provider_pinned_receipt_mismatch")
        }
    }

    package func loadPayload(_ reference: ScriptModuleReference) throws -> Data {
        let key = Data(reference.sourceFile.utf8).sha256Hex
        let cacheKey = Self.payloadCacheKey(sourceFile: reference.sourceFile, sourceSHA256: reference.sourceSHA256)
        if memoryPayloads, let cached = Self.payloadCache.data(for: cacheKey) { return cached }
        let payloadLimit = Self.maximumPayloadBytes(for: reference.sourceFile)
        let outputLimit = Self.maximumPayloadOutputBytes(for: payloadLimit)
        let output = try runOutput([key, reference.sourceSHA256, "--payload"], maximumBytes: outputLimit)
        let receipt = try JSONDecoder().decode(ResourcePayloadReceipt.self, from: output)
        guard try ScriptModuleCatalog.key(receipt.logicalPath) == ScriptModuleCatalog.key(reference.logicalPath),
              receipt.sourceFile == reference.sourceFile, receipt.sourceSHA256 == reference.sourceSHA256,
              let payload = Data(base64Encoded: receipt.payloadBase64),
              payload.count <= payloadLimit, payload.sha256Hex == reference.sourceSHA256 else {
            throw ResourceError.rejected("resource_provider_payload_identity_mismatch")
        }
        if memoryPayloads { Self.payloadCache.insert(payload, for: cacheKey) }
        return payload
    }

    package func loadPayload(sourceFile: String, sourceSHA256: String) throws -> Data {
        let key = Data(sourceFile.utf8).sha256Hex
        let cacheKey = Self.payloadCacheKey(sourceFile: sourceFile, sourceSHA256: sourceSHA256)
        if memoryPayloads, let cached = Self.payloadCache.data(for: cacheKey) { return cached }
        let payloadLimit = Self.maximumPayloadBytes(for: sourceFile)
        let outputLimit = Self.maximumPayloadOutputBytes(for: payloadLimit)
        let output = try runOutput([key, sourceSHA256, "--payload"], maximumBytes: outputLimit)
        let receipt = try JSONDecoder().decode(ResourcePayloadReceipt.self, from: output)
        guard receipt.sourceFile == sourceFile, receipt.sourceSHA256 == sourceSHA256,
              let payload = Data(base64Encoded: receipt.payloadBase64),
              payload.count <= payloadLimit, payload.sha256Hex == sourceSHA256 else {
            throw ResourceError.rejected("resource_provider_payload_identity_mismatch")
        }
        if memoryPayloads { Self.payloadCache.insert(payload, for: cacheKey) }
        return payload
    }

    private static func payloadCacheKey(sourceFile: String, sourceSHA256: String) -> String {
        Data((sourceFile + "\0" + sourceSHA256).utf8).sha256Hex
    }

    private func run(_ arguments: [String]) throws -> ScriptModuleReference {
        let data = try runOutput(arguments, maximumBytes: 16 * 1024)
        return try emitReceipt(JSONDecoder().decode(ScriptModuleReference.self, from: data))
    }

    private func runOutput(_ arguments: [String], maximumBytes: Int) throws -> Data {
        var retriedBadFileDescriptorLaunch = false
        while true {
            let process = Process()
            let output = Pipe()
            let done = DispatchSemaphore(value: 0)
            let readerDone = DispatchSemaphore(value: 0)
            let pipeOutput = ResourceProviderPipeOutput()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            let standardInput = FileHandle.nullDevice
            let reader = output.fileHandleForReading
            let writer = output.fileHandleForWriting
            // Foundation's Process closes the parent pipe writer while launching the
            // child, but the reader must be closed explicitly after capture completes.
            defer { try? reader.close() }
            let inputFD = standardInput.fileDescriptor
            let outputReadFD = reader.fileDescriptor
            let outputWriteFD = writer.fileDescriptor
            let inputOpenBeforeLaunch = providerDescriptorIsOpen(inputFD)
            let outputReadOpenBeforeLaunch = providerDescriptorIsOpen(outputReadFD)
            let outputWriteOpenBeforeLaunch = providerDescriptorIsOpen(outputWriteFD)
            process.standardInput = standardInput
            process.standardOutput = output
            process.terminationHandler = { _ in done.signal() }
            do {
                try process.run()
            } catch {
                if (error as NSError).domain == NSPOSIXErrorDomain,
                   (error as NSError).code == EBADF {
                    let detail = "resource_provider_process_launch_state=bad_file_descriptor " +
                        "input_fd=\(inputFD) input_open_before=\(inputOpenBeforeLaunch) input_open_after=\(providerDescriptorIsOpen(inputFD)) " +
                        "stdout_read_fd=\(outputReadFD) stdout_read_open_before=\(outputReadOpenBeforeLaunch) stdout_read_open_after=\(providerDescriptorIsOpen(outputReadFD)) " +
                        "stdout_write_fd=\(outputWriteFD) stdout_write_open_before=\(outputWriteOpenBeforeLaunch) stdout_write_open_after=\(providerDescriptorIsOpen(outputWriteFD)) " +
                        "stderr_open=\(providerDescriptorIsOpen(STDERR_FILENO)) open_fd_count=\(providerOpenDescriptorCount()) nofile_soft=\(providerNoFileLimit()) child_running=\(process.isRunning)"
                    FileHandle.standardError.write(Data((detail + "\n").utf8))
                }
                // Retry only a failed launch with no live child. Once launched, never
                // rerun a provider request that may already have written a receipt.
                if !retriedBadFileDescriptorLaunch, !process.isRunning,
                   (error as NSError).domain == NSPOSIXErrorDomain,
                   (error as NSError).code == EBADF {
                    retriedBadFileDescriptorLaunch = true
                    FileHandle.standardError.write(Data("resource_provider_process_launch_retry=bad_file_descriptor\n".utf8))
                    continue
                }
                throw providerBadFileDescriptorContext(error, operation: "resource_provider_process_launch")
            }
            let childPID = process.processIdentifier
            DispatchQueue.global(qos: .utility).async {
                pipeOutput.capture(reader, maximumBytes: maximumBytes, processIdentifier: childPID)
                readerDone.signal()
            }
            // Leave time to verify and publish a member after the worker's 120-second limit.
            if done.wait(timeout: .now() + .seconds(135)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                _ = readerDone.wait(timeout: .now() + .seconds(5))
                throw ResourceError.rejected("resource_provider_timeout")
            }
            if readerDone.wait(timeout: .now() + .seconds(5)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                _ = readerDone.wait(timeout: .now() + .seconds(5))
                throw ResourceError.rejected("resource_provider_output_timeout")
            }
            let data = try pipeOutput.take()
            guard process.terminationStatus == 0 else {
                throw ResourceError.rejected("resource_provider_failed")
            }
            return data
        }
    }
}
#endif
