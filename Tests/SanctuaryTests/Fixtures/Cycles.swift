import Foundation

@Pure
func isEven(_ n: Int) -> Bool { n == 0 ? true : isOdd(n - 1) }
@Pure
func isOdd(_ n: Int) -> Bool { n == 0 ? false : isEven(n - 1) }

func ping(_ n: Int) -> Int { n <= 0 ? 0 : pong(n - 1) }
func pong(_ n: Int) -> Int {
    _ = Date()
    return ping(n - 1)
}

@Pure
func entry() -> Int { ping(3) }
