import Foundation
import Testing

/// Every construct a real-world codebase uses has a fixture (`Fixtures/Coverage*.swift`) whose declarations carry their expected
/// inferred effects in a trailing `// expect:` comment. Each fixture runs in both modes. The matrix is in
/// `docs/coverage.md`.
@Suite struct CoverageTests {
    static let fixtures = [
        "CoverageClosures", "CoverageCbOrdering", "CoverageCbHashing", "CoverageCbEquality",
        "CoverageCbDecode", "CoverageCbEncode", "CoverageCbSequence", "CoverageCbDescription",
        "CoverageWrappers", "CoverageSwiftUI", "CoverageConditional", "CoverageBuilders",
        "CoverageKeyPaths", "CoverageDeclarations", "CoverageLiterals",
    ]

    @Test(arguments: fixtures)
    func fixtureMatchesItsExpectations(_ name: String) throws {
        let problems = try CoverageHarness.check(name)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }
}
