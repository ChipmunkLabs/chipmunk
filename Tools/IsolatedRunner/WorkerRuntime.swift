import Foundation
import CryptoKit
import Security
import Darwin

struct WorkerRuntimeManifest: Codable, Equatable {
    struct Entry: Codable, Equatable { let path: String; let sha256: String }
    let version: String
    let archiveSHA256: String
    let licensesArchiveSHA256: String
    let launcherSHA256: String
    let harnessSHA256: String
    let files: [Entry]
}

struct WorkerRuntime {
    #if arch(arm64)
    static let archiveSHA = "d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8"
    static let licensesSHA = "6ad47cac88184b0b23167ac7554c3a11f73f455c0df8420f4c32ec18a992759a"
    #elseif arch(x86_64)
    static let archiveSHA = "f42a1c210e73a27dcbecb5bafc0ef6733b5d9f2606c73fc714ecef3e3428cfc0"
    static let licensesSHA = "b6f820dda322f480ac51012a3ea5ae5ea3a6bfb805dcd6869421e18c20d237f9"
    #else
    static let archiveSHA = ""
    static let licensesSHA = ""
    #endif
    let python: URL
    let launcher: URL
    let harness: URL
    let digest: String

    static func fileHash(_ url: URL, limit: Int = 32*1024*1024) throws -> String {
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size=values.fileSize, (0...limit).contains(size) else { throw WorkerFailure.invalid }
        let handle=try FileHandle(forReadingFrom:url);defer{try? handle.close()}
        var hash=SHA256(), count=0
        while let data=try handle.read(upToCount:256*1024), !data.isEmpty {
            guard data.count<=limit-count else { throw WorkerFailure.invalid }
            count+=data.count;hash.update(data:data)
        }
        guard count==size else { throw WorkerFailure.changed }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    static func inspect(bundle: Bundle = .main, requireSandbox: Bool = true) throws -> Self {
        guard !requireSandbox || ExactCodeSigning.isRestrictedWorker() else { throw WorkerFailure.invalid }
        guard let resources=bundle.resourceURL,
              let executables=bundle.executableURL?.deletingLastPathComponent() else { throw WorkerFailure.invalid }
        let root=resources.appendingPathComponent("PythonRuntime",isDirectory:true)
        let manifestURL=resources.appendingPathComponent("IsolatedRuntimeManifest.json")
        let manifestData=try Data(contentsOf:manifestURL)
        guard manifestData.count<=512*1024 else { throw WorkerFailure.invalid }
        let manifest=try JSONDecoder().decode(WorkerRuntimeManifest.self,from:manifestData)
        guard try IsolatedPythonLimits.encode(manifest)==manifestData,
              manifest.version==IsolatedPythonLimits.runtimeVersion,manifest.archiveSHA256==archiveSHA,
              manifest.licensesArchiveSHA256==licensesSHA,
              (1...2000).contains(manifest.files.count),
              Set(manifest.files.map(\.path)).count==manifest.files.count else { throw WorkerFailure.invalid }
        let python=root.appendingPathComponent("bin/python3.13")
        let launcher=executables.appendingPathComponent("ChipmunkIsolatedPythonLauncher")
        let harness=resources.appendingPathComponent("named_unittest.py")
        guard try fileHash(launcher)==manifest.launcherSHA256,
              try fileHash(harness)==manifest.harnessSHA256,
              FileManager.default.isExecutableFile(atPath:python.path),
              FileManager.default.isExecutableFile(atPath:launcher.path) else { throw WorkerFailure.invalid }
        let keys:Set<URLResourceKey>=[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey,.fileSizeKey]
        guard let enumerator=FileManager.default.enumerator(at:root,includingPropertiesForKeys:Array(keys),options:[]) else { throw WorkerFailure.invalid }
        var actual:[WorkerRuntimeManifest.Entry]=[], total=0
        for case let url as URL in enumerator {
            let values=try url.resourceValues(forKeys:keys)
            guard values.isSymbolicLink != true, url.path.hasPrefix(root.path+"/") else { throw WorkerFailure.invalid }
            if values.isDirectory == true { continue }
            guard values.isRegularFile==true, let size=values.fileSize,size>=0,size<=32*1024*1024,
                  total<=96*1024*1024-size, actual.count<2000 else { throw WorkerFailure.invalid }
            total+=size
            let relative=String(url.path.dropFirst(root.path.count+1))
            actual.append(.init(path:relative,sha256:try fileHash(url)))
        }
        guard actual.sorted(by:{$0.path<$1.path})==manifest.files,
              actual.contains(where:{$0.path=="bin/python3.13"}),
              actual.contains(where:{$0.path=="licenses/LICENSE.cpython.txt"}) else { throw WorkerFailure.changed }
        return WorkerRuntime(python:python,launcher:launcher,harness:harness,digest:IsolatedPythonLimits.digest(manifestData))
    }
}

enum ExactCodeSigning {
    static func requirement(_ url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code)==errSecSuccess, let code,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),nil)==errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let dictionary=info as? [String:Any] else { return nil }
        let hashData = dictionary[kSecCodeInfoUnique as String] as? Data
        guard let hashData, hashData.count==20 || hashData.count==32 else { return nil }
        let hash=hashData.map{String(format:"%02x",$0)}.joined()
        return "cdhash H\""+hash+"\""
    }

    static func isRestrictedWorker() -> Bool {
        guard geteuid() != 0 else { return false }
        var selfCode:SecCode?
        guard SecCodeCopySelf(SecCSFlags(),&selfCode)==errSecSuccess,let selfCode else { return false }
        var staticCode:SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode,SecCSFlags(),&staticCode)==errSecSuccess,let staticCode,
              SecStaticCodeCheckValidity(staticCode,SecCSFlags(rawValue:kSecCSStrictValidate),nil)==errSecSuccess else { return false }
        var info:CFDictionary?
        guard SecCodeCopySigningInformation(staticCode,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let dictionary=info as? [String:Any],
              let entitlements=dictionary[kSecCodeInfoEntitlementsDict as String] as? [String:Any],
              entitlements["com.apple.security.app-sandbox"] as? Bool==true else { return false }
        // No network, file grants, sandbox inheritance, or exceptions.
        let allowed:Set<String>=["com.apple.security.app-sandbox","com.apple.developer.team-identifier","com.apple.application-identifier"]
        return Set(entitlements.keys).isSubset(of:allowed)
    }
}
