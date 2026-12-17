public func platformValue() -> Int {
    #if os(Windows)
        return otherPlatformHelper()
    #else
        return 0
    #endif
}

public func platformClocked() -> Int {
    #if os(Windows)
        return otherPlatformClocked()
    #else
        return 0
    #endif
}
