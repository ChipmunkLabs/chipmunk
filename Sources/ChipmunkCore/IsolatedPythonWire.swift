import Foundation
import CryptoKit

/// Wire protocol between the unsandboxed UI and the separately signed,
/// App Sandbox-restricted XPC worker. No host paths or executable argv cross it.
public enum IsolatedPythonLimits {
    public static let version = 1
    public static let maximumFiles = 24
    public static let maximumSourceBytes = 512 * 1024
    public static let maximumFileBytes = 256 * 1024
    public static let maximumWireBytes = 800 * 1024
    public static let maximumResponseBytes = 2 * 1024 * 1024
    public static let maximumOutputBytes = 256 * 1024
    public static let maximumSeconds = 30
    public static let runtimeVersion = "3.13.18"
    public static let serviceID = "com.kdh462009.chipmunk.isolated-python"
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    public static func decodeRequest(_ data: Data) throws -> IsolatedPythonRequest {
        guard data.count <= maximumWireBytes else { throw WireError.invalid }
        let request = try JSONDecoder().decode(IsolatedPythonRequest.self, from: data)
        guard request.valid, try encode(request) == data else { throw WireError.invalid }
        return request
    }
    public enum WireError: Error { case invalid }
    public static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    public static func validIdentifier(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (1...96).contains(bytes.count), let first = bytes.first,
              first == 95 || (65...90).contains(first) || (97...122).contains(first) else { return false }
        return bytes.dropFirst().allSatisfy {
            $0 == 95 || (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
        }
    }
    /// POSIX separators are bytes, not extended grapheme clusters. A slash
    /// or leading dot followed by a combining mark must still be recognized.
    public static func safePathComponents(_ value: String) -> [String]? {
        guard value.utf8.count <= 240, value.utf8.first != 0x2f,
              !value.utf8.contains(0x5c),
              value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        let raw = value.utf8.split(separator: 0x2f, omittingEmptySubsequences: false)
        guard (1...8).contains(raw.count), raw.allSatisfy({
            !$0.isEmpty && $0.first != 0x2e && $0.count <= 96
        }), let last = raw.last, let dot = last.lastIndex(of: 0x2e) else { return nil }
        let parts = raw.map { String(decoding: $0, as: UTF8.self) }
        let reserved = ["__pycache__", "node_modules", "site-packages", "venv"]
        guard parts.allSatisfy({ !reserved.contains($0.precomposedStringWithCanonicalMapping.lowercased()) }),
              ["py","txt","json","csv","toml","yaml","yml","ini","cfg","md"]
                .contains(String(decoding: last[last.index(after: dot)...], as: UTF8.self).lowercased()) else { return nil }
        return parts
    }
    public static func safePath(_ value: String) -> Bool {
        safePathComponents(value) != nil
    }
}

public struct IsolatedPythonFile: Codable, Equatable, Sendable {
    public let path: String
    public let content: Data
    public init(path: String, content: Data) { self.path = path; self.content = content }
    public var valid: Bool {
        guard IsolatedPythonLimits.safePath(path), content.count <= IsolatedPythonLimits.maximumFileBytes,
              !content.contains(0), let text = String(data: content, encoding: .utf8) else { return false }
        return !text.contains("-----BEGIN PRIVATE KEY-----") &&
               !text.contains("-----BEGIN RSA PRIVATE KEY-----") &&
               !text.contains("-----BEGIN OPENSSH PRIVATE KEY-----") &&
               !text.contains("-----BEGIN EC PRIVATE KEY-----")
    }
}

public struct IsolatedPythonSelection: Codable, Equatable, Sendable {
    public let path: String
    public let suite: String
    public let method: String
    public init(path: String, suite: String, method: String) { self.path=path; self.suite=suite;self.method=method }
    public var valid: Bool {
        IsolatedPythonLimits.safePath(path) && (path as NSString).pathExtension == "py" &&
        IsolatedPythonLimits.validIdentifier(suite) && IsolatedPythonLimits.validIdentifier(method) &&
        method.hasPrefix("test")
    }
}

public struct IsolatedPythonRequest: Codable, Equatable, Sendable {
    public let version: Int
    public let id: UUID
    public let files: [IsolatedPythonFile]
    public let selection: IsolatedPythonSelection
    public init(id: UUID = UUID(), files: [IsolatedPythonFile], selection: IsolatedPythonSelection) {
        version = IsolatedPythonLimits.version; self.id=id;self.files=files;self.selection=selection
    }
    public var valid: Bool {
        guard version == IsolatedPythonLimits.version, (1...IsolatedPythonLimits.maximumFiles).contains(files.count),
              files.allSatisfy(\.valid), selection.valid,
              files.reduce(0, { $0 + $1.content.count }) <= IsolatedPythonLimits.maximumSourceBytes,
              files.contains(where: { $0.path.utf8.elementsEqual(selection.path.utf8) }) else { return false }
        // Refuse canonical/case-insensitive name collisions and file/ancestor
        // collisions even on filesystems that could technically accept them.
        let paths = files.map { Data($0.path.precomposedStringWithCanonicalMapping.lowercased().utf8) }
        let distinct = Set(paths)
        guard distinct.count == paths.count else { return false }
        for path in paths {
            for slash in path.indices where path[slash] == 0x2f {
                if distinct.contains(Data(path[..<slash])) { return false }
            }
        }
        return true
    }
    public var sourceDigest: String? {
        files.first { $0.path.utf8.elementsEqual(selection.path.utf8) }.map { IsolatedPythonLimits.digest($0.content) }
    }
}

public struct IsolatedPythonStatus: Codable, Equatable, Sendable {
    public let version: Int
    public let runtime: String
    public let runtimeDigest: String
    public let ready: Bool
    public let issue: String?
    public init(version: Int, runtime: String, runtimeDigest: String, ready: Bool, issue: String?) {
        self.version=version;self.runtime=runtime;self.runtimeDigest=runtimeDigest;self.ready=ready;self.issue=issue
    }
}

public struct IsolatedPythonTestReceipt: Codable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let suite: String
    public let method: String
    public let sourceDigest: String
    public let testsRun: Int
    public let failures: Int
    public let errors: Int
    public let skipped: Int
    public let expectedFailures: Int
    public let unexpectedSuccesses: Int
    public var executedOne: Bool {
        testsRun == 1 && (0...1).contains(failures) && (0...1).contains(errors) &&
        failures + errors <= 1 && skipped == 0 && expectedFailures == 0 && unexpectedSuccesses == 0
    }
    public var passed: Bool { executedOne && failures == 0 && errors == 0 }
    public func matches(_ request: IsolatedPythonRequest) -> Bool {
        id == request.id.uuidString.lowercased() && path.utf8.elementsEqual(request.selection.path.utf8)
        && suite == request.selection.suite && method == request.selection.method
        && sourceDigest == request.sourceDigest
    }
}

public struct IsolatedPythonObservation: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case exited, timeout, outputLimit, resourceLimit, cancelled, rejected, launchFailed, cleanupUncertain
    }
    public let version: Int
    public let id: UUID
    public let runtime: String
    public let runtimeDigest: String
    public let outcome: Outcome
    public let exitCode: Int32?
    public let output: String
    public let changedPaths: [String]
    public let receipt: IsolatedPythonTestReceipt?
    public let cleanupConfirmed: Bool
    public let issue: String?
    public init(id: UUID, runtime: String, runtimeDigest: String, outcome: Outcome, exitCode: Int32?,
                output: String, changedPaths: [String], receipt: IsolatedPythonTestReceipt?, cleanupConfirmed: Bool, issue: String?) {
        version=IsolatedPythonLimits.version;self.id=id;self.runtime=runtime;self.runtimeDigest=runtimeDigest
        self.outcome=outcome;self.exitCode=exitCode;self.output=output;self.changedPaths=changedPaths
        self.receipt=receipt;self.cleanupConfirmed=cleanupConfirmed;self.issue=issue
    }
    /// Actual fixed runner observation, not a proof against a deliberately
    /// deceptive test or a claim about the full original repository.
    public func verifiedNamedExecution(_ request: IsolatedPythonRequest) -> Bool {
        guard version == IsolatedPythonLimits.version, id == request.id, outcome == .exited,
              runtime==IsolatedPythonLimits.runtimeVersion,runtimeDigest.utf8.count==64,
              runtimeDigest.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
              cleanupConfirmed, changedPaths.isEmpty, let receipt, receipt.matches(request), receipt.executedOne
        else { return false }
        return receipt.passed ? exitCode == 0 : exitCode == 1
    }
}

@objc(ChipmunkIsolatedPythonXPC)
public protocol ChipmunkIsolatedPythonXPC {
    func status(withReply: @escaping (Data) -> Void)
    func run(_ request: Data, withReply: @escaping (Data) -> Void)
    func cleanupAbandoned(withReply: @escaping (Bool)->Void)
    func cancel(_ id: String, withReply: @escaping (Bool) -> Void)
}
