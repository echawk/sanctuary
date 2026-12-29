import Foundation

/// One piece of code a macro wrote, as the compiler saved it.
///
/// A build with debug information keeps every expansion that holds code, so that a debugger can show it, in
/// `swift-generated-sources` in the temporary folder. The file's name ends in the macro's name and the kind of
/// expansion, and its last line says which text it replaces: `// original-source-range: /p/A.swift:10:19-10:29`.
public struct MacroExpansion: Sendable, Equatable {
    /// The letter the compiler uses for the kind of expansion.
    enum Kind: Character, Sendable {
        case freestanding = "f"
        case accessor = "a"
        case attributes = "r"
        case member = "m"
        case peer = "p"
        case conformance = "c"
        case extensions = "e"
        case preamble = "q"
        case body = "b"

        /// The word for it in `@attached(...)`.
        var role: String {
            switch self {
            case .freestanding: return "freestanding"
            case .accessor: return "accessor"
            case .attributes: return "memberAttribute"
            case .member: return "member"
            case .peer: return "peer"
            case .conformance, .extensions: return "extension"
            case .preamble: return "preamble"
            case .body: return "body"
            }
        }
    }
    struct Place: Hashable, Comparable, Sendable {
        var line: Int
        var column: Int
        static func < (a: Place, b: Place) -> Bool { (a.line, a.column) < (b.line, b.column) }
    }

    /// The file the compiler wrote, and the one the macro is used in (a source file, or another expansion).
    var path: String
    var text: String
    var file: String
    var start: Place
    var end: Place
    var kind: Kind
    /// The macro's name; nil when the file name abbreviates it.
    var name: String?
    /// Tells apart the uses of one macro at one place.
    var number: Int
    var written: Date

    init?(path: String, contents: String, written: Date) {
        let marker = "// original-source-range: "
        guard let at = contents.range(of: marker, options: .backwards) else { return nil }
        let line = contents[at.upperBound...].prefix { $0 != "\n" }
        // `/p/A.swift:10:19-10:29`, where the path itself may hold colons and dashes.
        let parts = line.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 4, let endColumn = Int(parts[parts.count - 1]),
            let startLine = Int(parts[parts.count - 3])
        else { return nil }
        let middle = parts[parts.count - 2].split(separator: "-")
        guard middle.count == 2, let startColumn = Int(middle[0]), let endLine = Int(middle[1]),
            let suffix = Self.suffix(of: path)
        else { return nil }
        self.path = path
        text = String(contents[..<at.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        file = parts.dropLast(3).joined(separator: ":")
        start = Place(line: startLine, column: startColumn)
        end = Place(line: endLine, column: endColumn)
        (kind, name, number) = suffix
        self.written = written
    }

    /// `...6loudlyfMf0_.swift`: the mangled name ends in the macro's name with its length, `fM`, the kind and a number.
    private static func suffix(of path: String) -> (Kind, String?, Int)? {
        var s = Substring((path as NSString).lastPathComponent)
        guard s.hasSuffix("_.swift") else { return nil }
        s = s.dropLast("_.swift".count)
        let digits = s.reversed().prefix { $0.isNumber }
        s = s.dropLast(digits.count)
        guard let letter = s.last, let kind = Kind(rawValue: letter), s.dropLast().hasSuffix("fM") else {
            return nil
        }
        let number = digits.isEmpty ? 0 : (Int(String(digits.reversed())) ?? 0) + 1
        let head = Array(s.dropLast(3))
        for n in 1..<max(head.count, 2) {
            let length = Array(String(n))
            let from = head.count - n
            guard from >= length.count else { break }
            if Array(head[(from - length.count)..<from]) == length, !head[from].isNumber {
                return (kind, String(head[from...]), number)
            }
        }
        return (kind, nil, number)
    }
}

/// The expansions of a build, by the file each one is used in.
public struct MacroExpansions: Sendable {
    private(set) var byFile: [String: [MacroExpansion]] = [:]

    public init() {}

    public var isEmpty: Bool { byFile.isEmpty }

    /// Where the compiler puts them, unless a build runs with a temporary folder of its own.
    public static var standardFolder: String {
        FileManager.default.temporaryDirectory.appendingPathComponent("swift-generated-sources").path
    }

    /// Reads the expansions used in `files`, directly or in another expansion. One that is older than the file it
    /// belongs to describes text that is gone, and is left out. `owned` asks that the folder belong to the user: the
    /// standard one may be in a place where others can write.
    public static func load(folder: String, files: [String], owned: Bool = false) -> MacroExpansions {
        let fm = FileManager.default
        var out = MacroExpansions()
        guard let names = try? fm.contentsOfDirectory(atPath: folder), !names.isEmpty else { return out }
        if owned {
            let owner = (try? fm.attributesOfItem(atPath: folder))?[.ownerAccountID] as? NSNumber
            guard owner?.uint32Value == getuid() else { return out }
        }
        var edited: [String: Date] = [:]
        for f in files {
            let canon = IndexData.canonical(f)
            edited[canon] = (try? fm.attributesOfItem(atPath: canon))?[.modificationDate] as? Date
        }
        for name in names.sorted() where name.hasPrefix("@__swiftmacro_") {
            let path = IndexData.canonical(folder + "/" + name)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8),
                let written = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                var e = MacroExpansion(path: path, contents: text, written: written)
            else { continue }
            e.file = IndexData.canonical(e.file)
            if let date = edited[e.file] {
                if written < date { continue }
            } else if !(e.file as NSString).lastPathComponent.hasPrefix("@__swiftmacro_") {
                continue
            }
            out.add(e)
        }
        return out
    }

    /// Two targets that compile one file write its expansions twice: the newest counts.
    private mutating func add(_ e: MacroExpansion) {
        let same = byFile[e.file, default: []].firstIndex {
            $0.start == e.start && $0.end == e.end && $0.kind == e.kind && $0.name == e.name
                && $0.number == e.number
        }
        guard let same else {
            byFile[e.file, default: []].append(e)
            return
        }
        if (byFile[e.file]?[same].written ?? .distantPast) < e.written { byFile[e.file]?[same] = e }
    }

    func used(in file: String) -> [MacroExpansion] {
        guard !byFile.isEmpty else { return [] }
        return byFile[IndexData.canonical(file)] ?? []
    }

    func used(in e: MacroExpansion) -> [MacroExpansion] { byFile[e.path] ?? [] }
}
