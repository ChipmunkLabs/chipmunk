import Foundation

/// Additional corroboration required only for a test declaration chosen in
/// the catalog. A generic positive summary cannot prove the selected name:
/// unittest -k, Rust, Swift and others can match unrelated qualified names.
/// Trusted local test code can still print arbitrary output; this is local
/// observation, not cryptographic attestation of which assertion ran.
enum CatalogCheckReceipt {
    static func execution(_ observed: ProjectTestObservation.Execution, runner: ProjectCheck,
                          sourcePath: String?, name: String?, output: String, javaType: String? = nil, dotnetType: String? = nil, rustQualified: String? = nil, swiftSuite: String? = nil, pythonSuite:String?=nil, pythonDigest:String?=nil, actualExit:Int32?=nil) -> ProjectTestObservation.Execution {
        guard sourcePath != nil || name != nil else { return observed }
        guard let sourcePath, let name, (1...128).contains(name.utf8.count),
              name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { return .unconfirmed }
        guard case .positive(let generalCount) = observed else { return observed }
        let literal = NSRegularExpression.escapedPattern(for: name)
        let range = NSRange(output.startIndex..<output.endIndex, in: output)
        func matches(_ expression: String) -> Int {
            guard let regex = try? NSRegularExpression(pattern: expression) else { return 0 }
            return min(1000, regex.numberOfMatches(in: output, range: range))
        }
        let exact: Int
        switch runner {
        case .nodeTest:
            // Native Node observer already demanded an exact TAP terminal
            // name. Catalog invocations target the one reviewed file.
            exact = generalCount
        case .python:
            exact = generalCount==1 && CatalogPythonIdentity.exactExecution(output:output,sourcePath:sourcePath,
                method:name,suite:pythonSuite,digest:pythonDigest,exit:actualExit) ? 1 : 0
        case .pytest:
            let path = NSRegularExpression.escapedPattern(for: sourcePath)
            exact = matches(#"(?m)^[ \t]*(?:\./)?"# + path + #"::(?:[^\s:]+::)*"# + literal + #"(?:\[[^\r\n]*\])?[ \t]+(?:PASSED|FAILED|ERROR)\b"#)
        case .cargo:
            guard let rustQualified else { return .unconfirmed }
            let qualified = NSRegularExpression.escapedPattern(for: rustQualified)
            exact = matches(#"(?m)^[ \t]*test[ \t]+"# + qualified + #"[ \t]+\.\.\.[ \t]+(?:ok|FAILED)[ \t]*$"#)
        case .go:
            exact = matches(#"(?m)^[ \t]*--- (?:PASS|FAIL):[ \t]+"# + literal + #"[ \t]+\("#)
        case .swift:
            // Swift Testing's simple-name console lines don't identify
            // their declaring target/suite. Do not infer named proof from them.
            guard let swiftSuite else { return .unconfirmed }
            let suite = NSRegularExpression.escapedPattern(for: swiftSuite)
            exact = matches(#"(?m)^[ \t]*Test Case '-\["# + suite + #"[ \t]+"# + literal + #"\]'[ \t]+(?:passed|failed)\b"#)
        case .gradle:
            guard let type = CatalogJavaType.className(from: sourcePath) else { return .unconfirmed }
            let className = NSRegularExpression.escapedPattern(for: type)
            let qualified = javaType.map(NSRegularExpression.escapedPattern(for:))
            let typed = qualified.map { "(?:" + $0 + "|" + className + ")" } ?? className
            exact = matches(#"(?m)^[ \t]*"# + typed + #"[ \t]+>[ \t]+"# + literal + #"(?:\(\))?[ \t]+(?:PASSED|FAILED)[ \t]*$"#)
        case .dotnet:
            guard let type = CatalogCSharpType.className(from: sourcePath), let dotnetType else { return .unconfirmed }
            let qualified = NSRegularExpression.escapedPattern(for: dotnetType)
            let basename = NSRegularExpression.escapedPattern(for: type)
            // A fixed exact FullyQualifiedName selector underlies this
            // observation; accept an exact terminal method with full/class
            // prefix or the runner's simple-name console presentation.
            let names = "(?:" + qualified + "\\." + literal + "|" + basename + "\\." + literal + "|" + literal + ")"
            exact = matches(#"(?m)^[ \t]*(?:Passed|Failed)[ \t]+"# + names + #"[ \t]+\[[^\r\n]{1,60}\][ \t]*$"#)
        default:
            // Generic counts from Maven or another runner
            // do not corroborate a selected declaration in their output.
            exact = 0
        }
        return exact > 0 ? .positive(min(generalCount, exact)) : .unconfirmed
    }
}
