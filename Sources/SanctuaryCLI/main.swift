import Foundation
import SanctuaryCore

let usage = """
    usage: sanctuary check [--config .sanctuary.yml] [--json report.json] [--report]
                           [--baseline file [--update-baseline]]
                           [--index-store dir | --build package [--target name]]
                           [-Werror group] [-Wwarning group] [-warnings-as-errors] [-suppress-warnings]
                           [--timings]
                           [--dependencies all|none|name,name] [--build-root dir]
                           [-strict-effects=minimal|targeted|complete]
                           <paths...>
      sanctuary assumptions [--config f] [index options] [--all] <paths...>
      sanctuary annotate [check options] [--only glob]... [--write] <paths...>
                          insert the inferred @Pure or @Effects(...) on every declaration require_annotations
                          checks and that has none; dry run unless --write
                          list the unchecked functions, assume and catalog entries a run rests on
      sanctuary why <function> [--effect name] [--show-contained] [index and config options] <paths...>
                          where each inferred effect of a function comes from: the shortest call chain to its
                          origin (catalog entry, assume, annotation, callback or unknown callee). <function> is a
                          qualified name or file:line
      sanctuary why --summary --effect name [options] <paths...>
                          count the project functions per origin of one effect
      --index-store dir   resolve calls with the type facts in a Swift index store
      --build package     run `swift build` on the package, then use the index store it wrote
                          (<paths...> defaults to <package>/Sources)
      --target name       with --build: build only that target
      --scratch dir       writable directory for temporary files (default: next to the index store)
      --dependencies sel  with an index: infer effects from the sources of the dependency packages (all, none, or
                          package names separated by commas; default: none, or `dependencies:` in the config)
      --build-root dir    SwiftPM scratch folder with workspace-state.json (default: found above the index store)
      --macro-expansions dir
                          the code that macros wrote, as a debug build saves it (default with an index: the
                          swift-generated-sources folder in the temporary folder; none reads none)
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
    var dependencyFlag: String?
    var dependencies: DependencySelection? { dependencyFlag.map(DependencySelection.init(flag:)) }
    var buildRoot: String?
    /// The folder with the code that macros wrote; `none` reads none.
    var macroExpansions: String?
    var timings = false
    var updateBaseline = false
    var printReport = false
    var listAll = false
    var write = false
    /// `why`: the effect to explain, and the switches.
    var effect: String?
    var showContained = false
    var summary = false
    /// `--only` globs: the files `annotate` edits (repeatable).
    var only: [String] = []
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

/// Options that take a value, and the switches, by spelling.
extension Options {
    static var valued: [String: WritableKeyPath<Options, String?>] {
        [
            "--config": \.configPath, "--json": \.jsonPath, "--baseline": \.baselinePath,
            "--index-store": \.indexStore, "--build": \.buildPackage, "--target": \.target,
            "--scratch": \.scratch, "--build-root": \.buildRoot, "--dependencies": \.dependencyFlag,
            "--effect": \.effect, "--macro-expansions": \.macroExpansions,
        ]
    }

    static var switches: [String: WritableKeyPath<Options, Bool>] {
        [
            "--report": \.printReport, "--timings": \.timings, "--update-baseline": \.updateBaseline,
            "--all": \.listAll, "--write": \.write, "--show-contained": \.showContained,
            "--summary": \.summary,
        ]
    }
}

func parseOptions(_ args: [String]) -> Options {
    let valued = Options.valued
    let flags = Options.switches
    var options = Options()
    var i = 0
    while i < args.count {
        let a = args[i]
        if let parsed = diagnosticFlag(args, at: i) {
            options.diagnosticFlags += parsed.flags
            i = parsed.next
            continue
        }
        if a == "--only" {
            guard i + 1 < args.count else { fail(usage) }
            options.only.append(args[i + 1])
            i += 2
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
    // `annotate --only`: the files to edit are the files whose declarations need an annotation, whatever
    // `require_annotations` says (that config describes what `check` enforces, not what may be annotated).
    config.requireAnnotations += options.only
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
    for f in report.functions where f.package == nil && (f.inferred.isEmpty == false || f.declared != nil) {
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

func note(_ s: String) { FileHandle.standardError.write(Data(("sanctuary: " + s + "\n").utf8)) }

func seconds(since t: Date) -> String { String(format: "%.1f", Date().timeIntervalSince(t)) }

/// The SwiftPM scratch folder that holds the dependencies: `--build-root`, else the one above the index store.
func buildRoot(_ options: Options, store: String) throws -> String {
    if let r = options.buildRoot { return absolute(r) }
    if let r = DependencySources.buildRoot(forStore: store) { return r }
    fail("sanctuary: no workspace-state.json above \(store); pass --build-root <SwiftPM scratch folder>")
}

/// What one run produced: the report, the annotation sites, the inputs read and the solved graph.
struct Analysis {
    var report: Report
    var sites: [AnnotationSite]
    var inputs: [SourceInput]
    var provenance: Provenance
}

/// The code that macros wrote: from the folder given, or with an index from where the compiler puts it.
func macroExpansions(_ options: Options, files: [String], indexed: Bool) -> MacroExpansions {
    if options.macroExpansions == "none" { return MacroExpansions() }
    if let folder = options.macroExpansions {
        guard FileManager.default.fileExists(atPath: folder) else {
            fail("sanctuary: no folder \(folder) (--macro-expansions)")
        }
        return MacroExpansions.load(folder: folder, files: files)
    }
    guard indexed else { return MacroExpansions() }
    return MacroExpansions.load(folder: MacroExpansions.standardFolder, files: files, owned: true)
}

/// Runs the analysis, with type facts when an index store was given or built.
func analyze(_ options: Options) throws -> Analysis {
    let t0 = Date()
    var (config, inputs) = try loadInputs(options)
    if let d = options.dependencies { config.dependencies = d }
    let severities = try DiagnosticOptions.make(config: config, flags: options.diagnosticFlags)
    var handle: IndexHandle?
    if let store = try indexStorePath(options) {
        let scratch = absolute(options.scratch ?? store + "/../sanctuary-scratch")
        if config.dependencies == .none {
            handle = try IndexHandle.load(storePath: store, files: inputs.map(\.path), scratch: scratch)
        } else {
            let root = try buildRoot(options, store: store)
            let deps = try DependencySources.load(
                selection: config.dependencies, buildRoot: root, store: store, scratch: scratch,
                projectFiles: inputs.map(\.path))
            handle = deps.handle
            inputs += deps.inputs
        }
    } else if config.dependencies != .none {
        fail("sanctuary: --dependencies needs an index (--index-store or --build)")
    }
    let t1 = Date()
    if options.timings { note("loaded index and \(inputs.count) files in \(seconds(since: t0)) s") }
    let expansions = macroExpansions(options, files: inputs.map(\.path), indexed: handle != nil)
    let (analysed, sites, provenance) = Analyzer.analyzeFull(
        inputs, config: config, index: handle, expansions: expansions)
    var report = analysed
    if options.timings { note("analysed in \(seconds(since: t1)) s") }
    report.diagnostics = DiagnosticOptions.apply(severities, to: report.diagnostics)
    return Analysis(report: report, sites: sites, inputs: inputs, provenance: provenance)
}

func printSummary(_ report: Report) {
    if let ix = report.index {
        let unknown = report.trust.unknownCallees.values.reduce(0, +)
        print(
            "sanctuary: index mode: \(ix.functionsIndexed) functions resolved by USR, "
                + "\(ix.functionsSyntactic - ix.functionsUnmatched) syntactically (file not in the index), "
                + "\(ix.functionsUnmatched) read by name (in the index, definition not found), "
                + "\(unknown) unknown callee sites in \(report.trust.unknownCallees.count) APIs")
        if ix.staleIndexUnits > 0 {
            note(
                "\(ix.staleIndexUnits) stale index units ignored (the source of "
                    + "\(ix.staleIndexFiles.count) files changed after they were written); "
                    + "a file with no fresh unit is read by name. Rebuild in debug, from a scratch path only "
                    + "the gate uses."
            )
        }
        if ix.dependencyFunctions > 0 {
            let sites = report.trust.dependencyUnknownCallees.values.reduce(0, +)
            print(
                "sanctuary: dependencies: \(ix.dependencyFunctions) functions inferred "
                    + "(\(ix.dependencyFunctionsSyntactic) read by name: not compiled here), "
                    + "\(sites) unknown callee sites in \(report.trust.dependencyUnknownCallees.count) APIs")
        }
    }
    let own = report.functions.filter { $0.package == nil }
    let checked = own.filter { $0.declared != nil }.count
    let warnings = report.diagnostics.filter { $0.severity == .warning }.count
    print(
        "sanctuary: \(own.count) functions, \(checked) checked, "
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
    // An entry that no lookup used is usually a spelling that matches nothing. It stays a warning: the entry may be
    // for code outside the analysed paths.
    let unused = report.trust.assumptions.filter { $0.kind == "assume" && $0.unused }
    for a in unused {
        print(
            "warning: assume entry '\(a.symbolOrFunction)' matched nothing in the analysed code "
                + "(check the spelling against 'sanctuary assumptions' in the README, and that the dependency "
                + "or path it names is analysed) [#UnusedAssumption]")
    }
    if all {
        for e in Catalog.builtinListing() {
            print(line("builtin", e.symbol, e.effects, e.reason ?? "shipped catalog", "builtin"))
            count += 1
        }
    }
    print(
        "sanctuary: \(count) assumptions" + (all ? " (including built-in entries)" : "")
            + (unused.isEmpty ? "" : ", \(unused.count) unused"))
}

/// `sanctuary assumptions`: analyses the paths and prints the assumptions. Never returns.
func runAssumptions(_ args: [String]) -> Never {
    let options = parseOptions(args)
    do {
        printAssumptions(try analyze(options).report, all: options.listAll)
        exit(0)
    } catch let usageError as DiagnosticOptions.UsageError {
        fail(usageError.description)
    } catch {
        fail("sanctuary: \(error)")
    }
}

/// `sanctuary annotate`: the same analysis as `check`, then the planned insertions. Dry run unless `--write`.
/// Never returns.
func runAnnotate(_ args: [String]) -> Never {
    let options = parseOptions(args)
    do {
        let analysis = try analyze(options)
        for d in analysis.report.parseErrors { print(d.rendered) }
        if !analysis.report.parseErrors.isEmpty {
            fail("sanctuary: \(analysis.report.parseErrors.count) parse errors")
        }
        let plan = Annotator.plan(
            analysis.inputs, sites: analysis.sites, only: options.only, checkModules: true)
        if !plan.unplaced.isEmpty {
            for loc in plan.unplaced {
                FileHandle.standardError.write(
                    Data("sanctuary: could not place an annotation at \(loc.file):\(loc.line)\n".utf8))
            }
            fail("sanctuary: nothing written")
        }
        for line in plan.outputLines { print(line) }
        print(plan.summary)
        if options.write {
            for (path, text) in plan.rewritten.sorted(by: { $0.key < $1.key }) {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        exit(0)
    } catch let usageError as DiagnosticOptions.UsageError {
        fail(usageError.description)
    } catch {
        fail("sanctuary: \(error)")
    }
}

func runOtherSubcommand(_ args: [String]) {
    if args.first == "why" { runWhy(Array(args.dropFirst())) }
    if args.first == "annotate" { runAnnotate(Array(args.dropFirst())) }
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
    if options.write || !options.only.isEmpty || options.effect != nil || options.showContained
        || options.summary
    {
        fail(usage)
    }
    do {
        let report = try analyze(options).report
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
