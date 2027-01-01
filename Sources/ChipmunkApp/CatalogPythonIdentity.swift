import Foundation
import CryptoKit
import ChipmunkCore

/// Exact declaration identity for ordinary trusted Python named checks.
/// One fixed script loads the reviewed relative path directly; no recursive
/// basename discovery, broad -k match, arbitrary model argv or shell.
enum CatalogPythonIdentity {
    static let harnessDigest = "6255370683bb88babaa787d1a6b574a26211209c17bd48fdfde755adac36d159"

    static func suite(in source: ProjectFile, method: String) -> String? {
        guard IsolatedPythonLimits.safePath(source.id), (source.id as NSString).pathExtension == "py" else { return nil }
        return IsolatedPythonSuiteSuggestion.suggest(source: source, method: method)
    }

    static func sourceDigest(_ source:ProjectFile)->String { IsolatedPythonLimits.digest(Data(source.text.utf8)) }
    static func markerID(_ digest:String)->String { "catalog-"+String(digest.prefix(32)) }

    static func arguments(source:ProjectFile,method:String)->[String]? {
        guard let suite=suite(in:source,method:method),
              let url=Bundle.module.url(forResource:"chipmunk-named-unittest",withExtension:"py"),
              let data=try? Data(contentsOf:url),data.count<=16*1024,
              IsolatedPythonLimits.digest(data)==harnessDigest else{return nil}
        let script=String(decoding:data,as:UTF8.self)
        guard script.utf8.elementsEqual(data) else{return nil}
        let digest=sourceDigest(source)
        // -I ignores injected/user path configuration; the installed
        // interpreter's ordinary global site libraries are still available.
        // This is NOT the separately sandboxed packaged Python runtime.
        return ["-I","-B","-c",script,".",source.id,suite,method,markerID(digest),digest]
    }

    static func display(arguments:[String],source:ProjectFile,name:String)->String? {
        guard arguments.count==10,Array(arguments.prefix(3))==["-I","-B","-c"],
              IsolatedPythonLimits.digest(Data(arguments[3].utf8))==harnessDigest,
              arguments[4]==".",arguments[5].utf8.elementsEqual(source.id.utf8),
              arguments[6]==suite(in:source,method:name),arguments[7]==name,
              arguments[9]==sourceDigest(source),arguments[8]==markerID(arguments[9]) else{return nil}
        return "-I -B [fixed exact unittest harness, SHA-256 " + String(harnessDigest.prefix(12)) + "…] " +
            source.id + "::" + arguments[6] + "." + name
    }

    /// Require the exact source-bound typed marker and normal one-test
    /// terminal evidence, not a namesake console line. Trusted test code can
    /// still lie; this is observed execution, never attestation.
    static func exactExecution(output:String,sourcePath:String,method:String,suite:String?,digest:String?,exit:Int32?)->Bool {
        guard let suite,let digest,let exit,digest.utf8.count==64 else{return false}
        let prefix="CHIPMUNK_NAMED_UNITTEST_RECEIPT:"
        let lines=output.split(whereSeparator:\.isNewline).filter{$0.hasPrefix(prefix)}
        guard lines.count==1,let proof=try? JSONDecoder().decode(IsolatedPythonTestReceipt.self,from:Data(lines[0].dropFirst(prefix.count).utf8)),
              proof.id==markerID(digest),proof.path.utf8.elementsEqual(sourcePath.utf8),
              proof.suite==suite,proof.method==method,proof.sourceDigest==digest,
              proof.executedOne else{return false}
        return proof.passed ? exit==0 : exit==1
    }
}
