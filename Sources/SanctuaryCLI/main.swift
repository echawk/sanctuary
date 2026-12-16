import Foundation
import SanctuaryCore

let usage = """
    usage: sanctuary check [--config .sanctuary.yml] [--json report.json] [--report]
                           [--baseline file [--update-baseline]] <paths...>
      --baseline file     fail only on violations that the file does not list
      --update-baseline   rewrite the baseline from the current violations and exit 0
      exit 0 clean, 1 violations, 2 usage or parse error
    """

struct Options {
    var configPath: String?
    var jsonPath: String?
    var baselinePath: String?
    var updateBaseline = false
    var printReport = false
    var paths: [String] = []
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(2)
}

func parseOptions(_ args: [String]) -> Options {
    let valued: [String: WritableKeyPath<Options, String?>] = [
        "--config": \.configPath, "--json": \.jsonPath, "--baseline": \.baselinePath,
    ]
    let flags: [String: WritableKeyPath<Options, Bool>] = [
        "--report": \.printReport, "--update-baseline": \.updateBaseline,
    ]
    var options = Options()
    var i = 0
    while i < args.count {
        let a = args[i]
        if let key = valued[a] {
            guard i + 1 < args.count else { fail(usage) }
            options[keyPath: key] = args[i + 1]
            i += 2
            continue
        }
        if let key = flags[a] {
            options[keyPath: key] = true
        } else if a.hasPrefix("-") {
            fail("unknown option \(a)\n" + usage)
        } else {
            options.paths.append(a)
        }
        i += 1
    }
    if options.paths.isEmpty || (options.updateBaseline && options.baselinePath == nil) { fail(usage) }
    return options
}
func loadInputs(_ options: Options) throws -> (Config, [SourceInput]) {
    var config = Config()
    if let p = options.configPath {
        config = try Config.load(path: p)
    } else if FileManager.default.fileExists(atPath: ".sanctuary.yml") {
        config = try Config.load(path: ".sanctuary.yml")
    }
    let files = try FileWalker.swiftFiles(under: options.paths, ignore: config.ignore)
    let inputs = files.map { f -> SourceInput in
        guard let text = try? String(contentsOfFile: f, encoding: .utf8) else {
            fail("\(f):1:1: error: cannot read file")
        }
        return SourceInput(path: f, text: text)
    }
    return (config, inputs)
}

func printFunctions(_ report: Report) {
    for f in report.functions where f.inferred.isEmpty == false || f.declared != nil {
        let declared =
            f.declared.map { $0.isEmpty ? "@Pure" : "@Effects(\($0.joined(separator: ", ")))" } ?? "-"
        let inferred = f.inferred.joined(separator: ", ")
        print("\(f.loc.file):\(f.loc.line): \(f.name) declared=\(declared) inferred=[\(inferred)]")
    }
}

/// Prints the diagnostics to show and returns whether any error remains.
func printDiagnostics(_ report: Report, options: Options) throws -> Bool {
    guard let path = options.baselinePath else {
        for d in report.diagnostics { print(d.rendered) }
        return report.diagnostics.contains { $0.severity == .error }
    }
    if options.updateBaseline {
        let baseline = Baseline(report: report)
        try baseline.json().write(to: URL(fileURLWithPath: path))
        print("sanctuary: baseline written to \(path): \(baseline.entries.count) entries")
        return false
    }
    guard let data = FileManager.default.contents(atPath: path) else {
        fail("sanctuary: cannot read baseline \(path) (create it with --update-baseline)")
    }
    let cmp = try Baseline(json: data).compare(report)
    let fresh = Set(cmp.new.map { "\($0.loc.file):\($0.loc.line):\($0.loc.column):\($0.message)" })
    for d in report.diagnostics {
        let isViolation = report.functions.contains { $0.violations.contains { $0.message == d.message } }
        if !isViolation || fresh.contains("\(d.loc.file):\(d.loc.line):\(d.loc.column):\(d.message)") {
            print(d.rendered)
        }
    }
    let other = report.diagnostics.contains { d in
        d.severity == .error
            && !report.functions.contains { $0.violations.contains { $0.message == d.message } }
    }
    print(
        "sanctuary: baseline \(path): \(cmp.suppressed) known, \(cmp.new.count) new, "
            + "\(cmp.stale.count) fixed (run --update-baseline to drop them)")
    return other || !cmp.new.isEmpty
}

func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    guard args.first == "check" else { fail(usage) }
    args.removeFirst()
    let options = parseOptions(args)
    do {
        let (config, inputs) = try loadInputs(options)
        let report = Analyzer.analyze(inputs, config: config)
        for d in report.parseErrors { print(d.rendered) }
        if !report.parseErrors.isEmpty { fail("sanctuary: \(report.parseErrors.count) parse errors") }
        let failed = try printDiagnostics(report, options: options)
        if options.printReport { printFunctions(report) }
        if let j = options.jsonPath {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(report).write(to: URL(fileURLWithPath: j))
        }
        let checked = report.functions.filter { $0.declared != nil }.count
        print(
            "sanctuary: \(report.functions.count) functions, \(checked) checked, "
                + "\(report.violationCount) violations, \(report.parseErrors.count) parse errors")
        exit(failed ? 1 : 0)
    } catch {
        fail("sanctuary: \(error)")
    }
}

main()
