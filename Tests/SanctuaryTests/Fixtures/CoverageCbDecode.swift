import Foundation

// `JSONDecoder.decode` and a container's `decode` run the source `init(from:)`.

struct Stamped: Codable {
    var n: Int
    init(n: Int) { self.n = n }  // expect: pure
    init(from decoder: Decoder) throws {  // expect: clock
        _ = Date()
        n = try decoder.singleValueContainer().decode(Int.self)
    }
    func encode(to encoder: Encoder) throws {  // expect: pure
        var c = encoder.singleValueContainer()
        try c.encode(n)
    }
}

struct Wrapper: Decodable {
    var inner: Stamped
    enum CodingKeys: String, CodingKey { case inner }
}

func decodesJSON(_ d: Data) throws -> Stamped {  // expect: clock
    try JSONDecoder().decode(Stamped.self, from: d)
}
func explicitInit(_ dec: Decoder) throws -> Stamped { try Stamped(from: dec) }  // expect: clock
func decodesNested(_ d: Data) throws -> Wrapper {  // expect: clock
    try JSONDecoder().decode(Wrapper.self, from: d)
}
func encodesJSON(_ s: Stamped) throws -> Data { try JSONEncoder().encode(s) }  // expect: pure
func plain(_ n: Int) -> Int { n + 1 }  // expect: pure
