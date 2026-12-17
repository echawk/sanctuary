import FixtureDep
import Foundation

@Pure func pureUsesPlain() -> Int { plainValue(3) }

@Pure func pureReadsClock() -> Date { readsClock() }

@Pure func pureViaMiddle() -> Date { viaMiddle() }

@Pure func pureLogs() { logsLine("x") }

@Pure func pureRolls() -> Int { rollsDice() }

@Pure func pureReadsEnvironment() -> String? { readsEnvironment() }

@Effects(.db) func dbCallsAnnotated() -> Date { fetchRow() }

@Pure func pureCallsAnnotated() -> Date { fetchRow() }

@Pure func pureCallsDeclaredPure() -> Int { declaredPure(1) }

@Pure func pureCallsC() -> Int32 { cSum(1, 2) }

@Pure func pureCallsCTick() -> Int32 { cTick() }

@Pure func pureOpensSocket() -> Int32 { openSocket() }

@Pure func pureReadsFd() -> Int { rawRead(0) }

@Pure func pureTotalArea() -> Int { totalArea(Square()) }

func unannotatedCallsClock() -> Date { readsClock() }

@Pure func pureUsesPlatformValue() -> Int { platformValue() }

@Pure func pureUsesPlatformClocked() -> Int { platformClocked() }
