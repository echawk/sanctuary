import Foundation

// A file the build skips whole (another platform). A `#if` branch of a compiled file calls into it, so the
// callee is found by name.
#if os(Windows)
    func otherPlatformHelper() -> Int { 1 }
    func otherPlatformClocked() -> Int {
        _ = Date()
        return 1
    }
#endif
