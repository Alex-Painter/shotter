import Foundation

public enum CounterStyle: String, CaseIterable, Codable {
    case numbers, letters, roman

    /// Label for the counter at zero-based `index`, starting at `start` (1-based).
    public func label(index: Int, start: Int = 1) -> String {
        let n = index + start
        switch self {
        case .numbers: return String(n)
        case .letters: return CounterStyle.letters(n)
        case .roman: return CounterStyle.roman(n)
        }
    }

    static func letters(_ n: Int) -> String {
        guard n > 0 else { return "" }
        var n = n, s = ""
        while n > 0 {
            n -= 1
            s = String(UnicodeScalar(UInt8(65 + n % 26))) + s
            n /= 26
        }
        return s
    }

    static func roman(_ n: Int) -> String {
        guard n > 0 else { return "" }
        let table: [(Int, String)] = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"),
                                      (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = n, s = ""
        for (v, r) in table { while n >= v { s += r; n -= v } }
        return s
    }
}
