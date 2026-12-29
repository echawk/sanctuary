import Testing

@testable import SanctuaryCore

/// Objective-C messages beyond the programs of `Fixtures/LanguageMessages.swift`: names that mean something else.
@Suite struct MessageTests {
    private func inferred(_ source: String) throws -> [[String]] {
        let source = "import ObjectiveC\n" + source
        var reports = [Analyzer.analyze([SourceInput(path: "Snippet.swift", text: source)])]
        if IndexHarness.available { reports.append(try MessageHarness.analyze(source)) }
        return reports.map { r in r.functions.first { $0.name.hasPrefix("probe(") }?.inferred ?? ["<missing>"]
        }
    }

    private static let window = "class Window: NSObject { @objc func resize() {} }\n"

    @Test func aPerformOfTheSource() throws {
        let own = """
            class Pane { func perform(_ s: Selector) { print("x") } }
            func probe(_ p: Pane) { p.perform(#selector(Window.resize)) }
            """
        for found in try inferred(Self.window + own) { #expect(found == ["log"]) }
        let global = """
            func perform(_ s: Selector) { print("x") }
            func probe() { perform(#selector(Window.resize)) }
            """
        for found in try inferred(Self.window + global) { #expect(found == ["log"]) }
    }

    @Test func aMethodThatOtherModulesOverride() throws {
        let open = """
            open class Window: NSObject { @objc open func resize() {} }
            func probe(_ w: Window) { w.perform(#selector(Window.resize)) }
            """
        for found in try inferred(open) { #expect(found == ["unknown"]) }
    }

    @Test func aMethodInAnExtension() throws {
        let source = """
            extension Window { @objc func note() { print("x") } }
            func probe(_ w: Window) { w.perform(#selector(Window.note)) }
            """
        for found in try inferred(Self.window + source) { #expect(found == ["log"]) }
    }

    /// An object bound to a name, or behind `?`, is of the class that its declaration says.
    @Test func whereTheObjectComesFrom() throws {
        for (code, effects) in [
            ("let w = Window(); w.perform(#selector(Window.resize))", []),
            ("let w: Window? = Window(); w?.perform(#selector(Window.resize))", []),
            ("let w: NSObject = Window(); w.perform(#selector(Window.resize))", ["unknown"]),
        ] {
            for found in try inferred(Self.window + "func probe() { \(code) }") {
                #expect(found == effects, "\(code)")
            }
        }
    }
}
