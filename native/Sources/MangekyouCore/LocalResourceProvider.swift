#if os(macOS)
import Foundation
import Darwin

package struct LocalResourceProvider: Sendable {
    let executable: URL
    let cache: [String: ScriptModuleReference]
    let environment: [String: String]?

    package init(executable: URL, cache: [String: ScriptModuleReference] = [:],
                 environment: [String: String]? = nil) {
        self.executable = executable
        self.cache = cache
        self.environment = environment
    }

    private func emitReceipt(_ reference: ScriptModuleReference) throws -> ScriptModuleReference {
        let receipt = try JSONEncoder().encode(reference)
        FileHandle.standardError.write(Data("supplied_resource=".utf8) + receipt + Data([10]))
        return reference
    }

    package func load(_ logical: String) throws -> ScriptModuleReference {
        let key = try ScriptModuleCatalog.key(logical).sha256Hex
        if let reference = cache[key] { return try emitReceipt(reference) }
        return try run([key])
    }

    package func materialize(_ reference: ScriptModuleReference, in directory: SafeDirectory) throws {
        if (try? directory.withFile(reference.sourceFile) { _, _ in true }) == true { return }
        let key = Data(reference.sourceFile.utf8).sha256Hex
        guard try run([key, reference.sourceSHA256]) == reference else {
            throw ResourceError.rejected("resource_provider_pinned_receipt_mismatch")
        }
    }

    private func run(_ arguments: [String]) throws -> ScriptModuleReference {
        let process = Process()
        let output = Pipe()
        let done = DispatchSemaphore(value: 0)
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        // Leave time to verify and publish a member after the worker's 120-second limit.
        if done.wait(timeout: .now() + .seconds(135)) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw ResourceError.rejected("resource_provider_timeout")
        }
        guard process.terminationStatus == 0 else {
            throw ResourceError.rejected("resource_provider_failed")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard data.count <= 16 * 1024 else { throw ResourceError.rejected("resource_provider_receipt_limit") }
        let reference = try JSONDecoder().decode(ScriptModuleReference.self, from: data)
        return try emitReceipt(reference)
    }
}
#endif
