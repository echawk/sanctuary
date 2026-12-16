import Foundation
import SanctuaryCore

let usage = """
usage: sanctuary check [--config .sanctuary.yml] [--json report.json] [--report] <paths...>
  exit 0 clean, 1 violations, 2 usage or parse error
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(2)
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.first == "check" else { fail(usage) }
args.removeFirst()

var configPath: String?
var jsonPath: String?
var printReport = false
var paths: [String] = []
var i = 0
while i < args.count {
    switch args[i] {
    case "--config", "--json":
        guard i + 1 < args.count else { fail(usage) }
        if args[i] == "--config" { configPath = args[i + 1] } else { jsonPath = args[i + 1] }
        i += 2
    case "--report": printReport = true; i += 1
    case let a where a.hasPrefix("-"): fail("unknown option \(a)\n" + usage)
    default: paths.append(args[i]); i += 1
    }
}
guard !paths.isEmpty else { fail(usage) }

do {
    var config = Config()
    if let p = configPath { config = try Config.load(path: p) }
    else if FileManager.default.fileExists(atPath: ".sanctuary.yml") { config = try Config.load(path: ".sanctuary.yml") }
    let files = try FileWalker.swiftFiles(under: paths, ignore: config.ignore)
    var inputs: [SourceInput] = []
    for f in files {
        guard let text = try? String(contentsOfFile: f, encoding: .utf8) else { fail("\(f):1:1: error: cannot read file") }
        inputs.append(SourceInput(path: f, text: text))
    }
    let report = Analyzer.analyze(inputs, config: config)
    for d in report.parseErrors { print(d.rendered) }
    for d in report.diagnostics { print(d.rendered) }
    if printReport {
        for f in report.functions where f.inferred.isEmpty == false || f.declared != nil {
            let decl = f.declared.map { $0.isEmpty ? "@Pure" : "@Effects(\($0.joined(separator: ", ")))" } ?? "-"
            print("\(f.loc.file):\(f.loc.line): \(f.name) declared=\(decl) inferred=[\(f.inferred.joined(separator: ", "))]")
        }
    }
    if let j = jsonPath {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(report).write(to: URL(fileURLWithPath: j))
    }
    let checked = report.functions.filter { $0.declared != nil }.count
    print("sanctuary: \(report.functions.count) functions, \(checked) checked, \(report.violationCount) violations, \(report.parseErrors.count) parse errors")
    if !report.parseErrors.isEmpty { exit(2) }
    exit(report.diagnostics.contains { $0.severity == .error } ? 1 : 0)
} catch {
    fail("sanctuary: \(error)")
}
