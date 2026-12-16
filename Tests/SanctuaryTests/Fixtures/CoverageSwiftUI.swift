import SwiftUI

// SwiftUI views: framework wrappers (`@State`, `@Environment`) and view builders. The framework is not in the
// catalog, so a view body is conservatively `.unknown`.

struct CounterView: View {
    @State private var count = 0
    @Environment(\.dismiss) private var dismiss
    var body: some View {  // expect: unknown
        VStack {
            Text("\(count)")
            Button("add") { count += 1 }
        }
    }
    func bump() { count += 1 }  // expect: pure
    func close() { dismiss() }  // expect: unknown
}
