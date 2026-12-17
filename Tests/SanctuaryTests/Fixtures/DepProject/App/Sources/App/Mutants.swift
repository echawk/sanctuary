import FixtureDep

@Pure func mutantDirect0() -> Int { m0(1) }
@Pure func mutantVia0() -> Int { mid0(1) }

@Pure func mutantDirect1() -> Int { m1(1) }
@Pure func mutantVia1() -> Int { mid1(1) }

@Pure func mutantDirect2() -> Int { m2(1) }
@Pure func mutantVia2() -> Int { mid2(1) }

@Pure func mutantDirect3() -> Int { m3(1) }
@Pure func mutantVia3() -> Int { mid3(1) }

@Pure func mutantDirect4() -> Int { m4(1) }
@Pure func mutantVia4() -> Int { mid4(1) }

@Pure func mutantDirect5() -> Int { m5(1) }
@Pure func mutantVia5() -> Int { mid5(1) }

@Pure func mutantDirect6() -> Int { m6(1) }
@Pure func mutantVia6() -> Int { mid6(1) }

@Pure func mutantDirect7() -> Int { m7(1) }
@Pure func mutantVia7() -> Int { mid7(1) }

@Pure func mutantDirect8() -> Int { m8(1) }
@Pure func mutantVia8() -> Int { mid8(1) }

@Pure func mutantDirect9() -> Int { m9(1) }
@Pure func mutantVia9() -> Int { mid9(1) }

// Project-local unsafe, for the mutation test of `contain_unsafe`: the markers become unsafe statements.
@Pure func appUnsafeDirect0() -> Int {
    // MUTATE app0
    return 1
}
func appUnsafeHelper0() -> Int {
    // MUTATE app0
    return 1
}
@Pure func appUnsafeVia0() -> Int { appUnsafeHelper0() }

@Pure func appUnsafeDirect1() -> Int {
    // MUTATE app1
    return 1
}
func appUnsafeHelper1() -> Int {
    // MUTATE app1
    return 1
}
@Pure func appUnsafeVia1() -> Int { appUnsafeHelper1() }

@Pure func appUnsafeDirect2() -> Int {
    // MUTATE app2
    return 1
}
func appUnsafeHelper2() -> Int {
    // MUTATE app2
    return 1
}
@Pure func appUnsafeVia2() -> Int { appUnsafeHelper2() }
