import Foundation
import Testing

@testable import SanctuaryCore

/// The SwiftUI catalog (CatalogSwiftUI.swift): view construction and modifiers are pure, anything uncatalogued stays
/// `.unknown`, and an effect inside a `body` or an action closure is still caught.
@Suite struct SwiftUICatalogTests {
    private func inferred(_ text: String, _ name: String) -> [String] {
        let r = Analyzer.analyze([SourceInput(path: "Sources/A.swift", text: text)], config: Config())
        let match = r.functions.first {
            $0.name.hasPrefix(name + "(") || $0.name.contains("." + name + "(")
                || $0.name.contains("." + name + " {")
        }
        return match?.inferred ?? ["<missing>"]
    }

    private func view(_ content: String) -> String {
        """
        import SwiftUI
        struct V: View {
            @State private var n = 0
            var body: some View {
                \(content)
            }
        }
        """
    }

    @Test func recordsTheSDKItWasCheckedAgainst() {
        #expect(Catalog.swiftUISDK.contains("27.3"))
        let font = Catalog.documented.first { $0.symbol == "SwiftUI.View.font" }
        #expect((font?.reason ?? "").contains("27.3"))
    }

    @Test func constructionAndModifiersArePure() {
        let body = """
            NavigationStack {
                List {
                    ForEach([1, 2], id: \\.self) { i in
                        HStack { Label("a", systemImage: "x"); Spacer(); Text("\\(i)").font(.caption) }
                    }
                }
                .navigationTitle("t").toolbar { ToolbarItem(placement: .confirmationAction) { Button("ok") {} } }
            }
            """
        #expect(inferred(view(body), "body") == [])
    }

    @Test func aStateWriteInAnActionIsLocal() {
        #expect(inferred(view("Button(\"go\") { n += 1 }"), "body") == [])
    }

    @Test func anUncataloguedModifierStaysUnknown() {
        #expect(inferred(view("Text(\"x\").brandNewModifier()"), "body").contains("unknown"))
        #expect(inferred(view("BrandNewView()"), "body").contains("unknown"))
    }

    // MARK: mutations: a real effect routed through the catalogued path is caught

    @Test func anEffectInsideBodyIsCaught() {
        #expect(inferred(view("Text(\"\\(Date())\").padding()"), "body") == ["clock"])
        #expect(inferred(view("VStack { Text(String(describing: Date.now)) }"), "body") == ["clock"])
    }

    @Test func anEffectInAnActionClosureIsCaught() {
        let actions = [
            "Button(\"x\") { print(1) }",
            "Text(\"x\").onAppear { print(1) }",
            "Text(\"x\").task { print(1) }",
            "Text(\"x\").onChange(of: n) { print(1) }",
            "Text(\"x\").onSubmit { print(1) }",
            "Text(\"x\").onTapGesture { print(1) }",
        ]
        for a in actions { #expect(inferred(view(a), "body") == ["log"], "\(a)") }
    }

    @Test func aProjectFunctionNamedLikeAModifierIsNotMaskedByTheCatalog() {
        let src = """
            import SwiftUI
            extension View { func padding(loud: Bool) -> some View { print(1); return self } }
            struct V: View { var body: some View { Text("x").padding(loud: true) } }
            """
        #expect(inferred(src, "body") == ["log"])
    }
}
