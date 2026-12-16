import Foundation
import SanctuaryCore

let usage = """
    usage: sanctuary check [--config .sanctuary.yml] [--json report.json] [--report]
                           [--baseline file [--update-baseline]]
                           [--index-store dir | --build package [--target name]]
                           [-Werror group] [-Wwarning group] [-warnings-as-errors] [-suppress-warnings]
                           [-strict-effects=minimal|targeted|complete]
                           <paths...>
      sanctuary assumptions [--config f] [index options] [--all] <paths...>
                          list the unchecked functions, assume and catalog entries a run rests on
      --index-store dir   resolve calls with the type facts in a Swift index store
      --build package     run `swift build` on the package, then use the index store it wrote
                          (<paths...> defaults to <package>/Sources)
      --target name       with --build: build only that target
      --scratch dir       writable directory for temporary files (default: next to the index store)
      --baseline file     fail only on violations that the file does not list
      --update-baseline   rewrite the baseline from the current violations and exit 0
      -Werror group       make the warnings of a diagnostic group errors (repeatable)
      -Wwarning group     keep a group's warnings as warnings (repeatable; not for error groups)
      -warnings-as-errors make every warning an error
      -suppress-warnings  hide the remaining warnings (not with -Werror or -warnings-as-errors)
      sanctuary print-diagnostic-groups         list the diagnostic groups and their default severity
      sanctuary dump-index <store> <files...>   print the index occurrences of the files
      exit 0 clean or warnings only, 1 errors, 2 usage, parse or index error
    """

struct Options {
    var configPath: String?
    var jsonPath: String?
    var baselinePath: String?
    var indexStore: String?
    var buildPackage: String?
    var target: String?
    var scratch: String?
    var updateBaseline = false
    var printReport = false
    var listAll = false
    /// The level given by `-strict-effects=`; nil when the config file decides.
    var strictEffects: StrictEffects?
    /// Diagnostic flags as typed, e.g. `-Werror`, `UndeclaredEffect`, `-suppress-warnings`.
    var diagnosticFlags: [String] = []
    var paths: [String] = []
}

/// An absolute, normalised path (the index database needs one).
func absolute(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.path }

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(2)
}

/// A severity flag at `args[i]`, with its group when it takes one, and the index after it.
func diagnosticFlag(_ args: [String], at i: Int) -> (flags: [String], next: Int)? {
    switch args[i] {
    case "-Werror", "-Wwarning":
        guard i + 1 < args.count else { fail(usage) }
        return ([args[i], args[i + 1]], i + 2)
    case "-warnings-as-errors", "-suppress-warnings":
        return ([args[i]], i + 1)
    default:
        return nil
    }
}

func parseOptions(_ args: [String]) -> Options {
    let valued: [String: WritableKeyPath<Options, String?>] = [
        "--config": \.configPath, "--json": \.jsonPath, "--baseline": \.baselinePath,
        "--index-store": \.indexStore, "--build": \.buildPackage, "--target": \.target,
        "--scratch": \.scratch,
    ]
    let flags: [String: WritableKeyPath<Options, Bool>] = [
        "--report": \.printReport, "--update-baseline": \.updateBaseline, "--all": \.listAll,
    ]
    var options = Options()
    var i = 0
    while i < args.count {
        let a = args[i]
        if let parsed = diagnosticFlag(args, at: i) {
            options.diagnosticFlags += parsed.flags
            i = parsed.next
            continue
        }
        if a.hasPrefix("-strict-effects=") {
            options.strictEffects = strictLevel(a)
            i += 1
            continue
        }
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
    if let p = options.buildPackage, options.paths.isEmpty { options.paths = [p + "/Sources"] }
    requireValid(options)
    return options
}

/// The level of a `-strict-effects=<level>` flag; any other level is a usage error.
func strictLevel(_ flag: String) -> StrictEffects {
    let level = String(flag.dropFirst("-strict-effects=".count))
    guard let s = StrictEffects(rawValue: level) else {
        fail("sanctuary: invalid -strict-effects level '\(level)'; use minimal, targeted or complete")
    }
    return s
}

/// Exits with the usage text when the options cannot be used together.
func requireValid(_ options: Options) {
    if options.paths.isEmpty || (options.updateBaseline && options.baselinePath == nil)
        || (options.indexStore != nil && options.buildPackage != nil)
    {
        fail(usage)
    }
}

/// The index store to read: the given one, or the result of building the package.
func indexStorePath(_ options: Options) throws -> String? {
    if let s = options.indexStore { return s }
    guard let pkg = options.buildPackage else { return nil }
    return try IndexBuild.build(package: pkg, target: options.target)
}

func loadInputs(_ options: Options) throws -> (Config, [SourceInput]) {
    var config = Config()
    if let p = options.configPath {
        config = try Config.load(path: p)
    } else if FileManager.default.fileExists(atPath: ".sanctuary.yml") {
        config = try Config.load(path: ".sanctuary.yml")
    }
    if let level = options.strictEffects { config.strictEffects = level }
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

func dumpIndex(_ args: [String]) -> Never {
    do {
        let store = args[1]
        let scratch = absolute(store + "/../sanctuary-scratch")
        print(try IndexStoreLocator.dump(storePath: store, files: Array(args[2...]), scratch: scratch))
        exit(0)
    } catch { fail("sanctuary: \(error)") }
}

/// Runs the analysis, with type facts when an index store was given or built.
func analyze(_ options: Options) throws -> Report {
    let (config, inputs) = try loadInputs(options)
    let severities = try DiagnosticOptions.make(config: config, flags: options.diagnosticFlags)
    var handle: IndexHandle?
    if let store = try indexStorePath(options) {
        let scratch = absolute(options.scratch ?? store + "/../sanctuary-scratch")
        handle = try IndexHandle.load(storePath: store, files: inputs.map(\.path), scratch: scratch)
    }
    var report = Analyzer.analyze(inputs, config: config, index: handle)
    report.diagnostics = DiagnosticOptions.apply(severities, to: report.diagnostics)
    return report
}

func printSummary(_ report: Report) {
    if let ix = report.index {
        let unknown = report.trust.unknownCallees.values.reduce(0, +)
        print(
            "sanctuary: index mode: \(ix.functionsIndexed) functions resolved by USR, "
                + "\(ix.functionsSyntactic) syntactically (file not in the index), "
                + "\(unknown) unknown callee sites in \(report.trust.unknownCallees.count) APIs")
    }
    let checked = report.functions.filter { $0.declared != nil }.count
    let warnings = report.diagnostics.filter { $0.severity == .warning }.count
    print(
        "sanctuary: \(report.functions.count) functions, \(checked) checked, "
            + "\(report.violationCount) violations, \(warnings) warnings, "
            + "\(report.parseErrors.count) parse errors")
}

/// `sanctuary assumptions`: one line per assumption the run rests on, then the count. `--all` adds the built-in
/// catalog entries.
func printAssumptions(_ report: Report, all: Bool) {
    func line(_ kind: String, _ symbol: String, _ effects: [String], _ reason: String, _ origin: String)
        -> String
    {
        let shown = effects.isEmpty ? "[]" : "[" + effects.joined(separator: ", ") + "]"
        return "\(origin): \(kind) '\(symbol)' effects=\(shown) reason: \(reason)"
    }
    for a in report.trust.assumptions {
        print(line(a.kind, a.symbolOrFunction, a.effects, a.reason, a.locOrConfig))
    }
    var count = report.trust.assumptions.count
    if all {
        for e in Catalog.builtinListing() {
            print(line("builtin", e.symbol, e.effects, e.reason ?? "shipped catalog", "builtin"))
            count += 1
        }
    }
    print("sanctuary: \(count) assumptions" + (all ? " (including built-in entries)" : ""))
}

/// `sanctuary assumptions`: analyses the paths and prints the assumptions. Never returns.
func runAssumptions(_ args: [String]) -> Never {
    let options = parseOptions(args)
    do {
        printAssumptions(try analyze(options), all: options.listAll)
        exit(0)
    } catch let usageError as DiagnosticOptions.UsageError {
        fail(usageError.description)
    } catch {
        fail("sanctuary: \(error)")
    }
}

func runOtherSubcommand(_ args: [String]) {
    if args.first == "dump-index", args.count >= 3 { dumpIndex(args) }
    if args == ["print-diagnostic-groups"] {
        for line in DiagnosticGroup.listing() { print(line) }
        exit(0)
    }
    if args.first == "assumptions" { runAssumptions(Array(args.dropFirst())) }
}

func main() {
    var args = Array(CommandLine.arguments.dropFirst())
    runOtherSubcommand(args)
    guard args.first == "check" else { fail(usage) }
    args.removeFirst()
    let options = parseOptions(args)
    do {
        let report = try analyze(options)
        for d in report.parseErrors { print(d.rendered) }
        if !report.parseErrors.isEmpty { fail("sanctuary: \(report.parseErrors.count) parse errors") }
        let failed = try printDiagnostics(report, options: options)
        if options.printReport { printFunctions(report) }
        if let j = options.jsonPath {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(report).write(to: URL(fileURLWithPath: j))
        }
        printSummary(report)
        exit(failed ? 1 : 0)
    } catch let usageError as DiagnosticOptions.UsageError {
        fail(usageError.description)
    } catch {
        fail("sanctuary: \(error)")
    }
}

main()
