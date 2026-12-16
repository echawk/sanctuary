import Foundation

// `JSONEncoder.encode` and a container's `encode` run the source `encode(to:)`.

struct Loud: Codable {
    var n: Int
    func encode(to encoder: Encoder) throws {  // expect: log
        print(n)
        var c = encoder.singleValueContainer()
        try c.encode(n)
    }
    init(n: Int) { self.n = n }  // expect: pure
    init(from decoder: Decoder) throws {  // expect: pure
        n = try decoder.singleValueContainer().decode(Int.self)
    }
}

func encodesJSON(_ l: Loud) throws -> Data { try JSONEncoder().encode(l) }  // expect: log
func encodesList(_ l: [Loud]) throws -> Data { try JSONEncoder().encode(l) }  // expect: log
func decodesJSON(_ d: Data) throws -> Loud { try JSONDecoder().decode(Loud.self, from: d) }  // expect: pure
