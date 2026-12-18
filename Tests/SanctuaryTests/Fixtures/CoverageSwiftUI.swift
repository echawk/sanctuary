import SwiftUI

// SwiftUI views: framework wrappers (`@State`, `@Environment`) and view builders. The catalog (CatalogSwiftUI.swift)
// lists the views and modifiers that describe UI as pure; any other SwiftUI symbol stays unknown.

struct CounterView: View {
    @State private var count = 0
    @Environment(\.dismiss) private var dismiss
    var body: some View {  // expect: pure
        VStack(spacing: 8) {
            Text("\(count)").font(.title).padding()
            Button("add") { count += 1 }.buttonStyle(.bordered)
        }
        .navigationTitle("Counter")
    }
    func bump() { count += 1 }  // expect: pure
    func close() { dismiss() }  // expect: unknown
}

struct UnlistedView: View {
    var body: some View {  // expect: unknown
        Text("x").onHover { _ in }
    }
}

struct ActionView: View {
    var body: some View {  // expect: clock
        Button("now") { _ = Date() }
    }
}
