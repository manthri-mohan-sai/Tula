import Foundation

/// Consonant key for Indian English and romanised Indian names: v/w, z/j, p/f(ph), s/sh and aspirates merge, vowels drop.
/// It keeps k, g, s, j and ch apart, so "cake" and "cash" differ.
enum IndianPhonetics {
    static func key(_ word: String) -> String {
        var s = Array(word.lowercased().filter(\.isLetter))
        var out: [Character] = []
        // Doubled letters are one sound, except "cc" before e/i ("access").
        s = s.enumerated().filter { i, c in i == 0 || c != s[i - 1] || c == "c" }.map(\.element)
        var i = 0
        func at(_ k: Int) -> Character? { k < s.count ? s[k] : nil }
        while i < s.count {
            let c = s[i], next = at(i + 1)
            var step = 1
            switch c {
            case "a", "e", "i", "o", "u": if i == 0 { out.append("A") }
            case "y", "h": if i == 0 { out.append(c) }
            case "p", "f": out.append("p"); if next == "h" { step = 2 }
            case "v", "w": out.append("v")
            case "z", "j": out.append("j"); if next == "h" { step = 2 }
            case "x": out += ["k", "s"]
            case "q": out.append("k")
            case "c":
                if next == "h" { out.append("c"); step = 2 }
                else if next == "c", let n = at(i + 2), "ei".contains(n) { out += ["k", "s"]; step = 2 }
                else if let n = next, "eiy".contains(n) { out.append("s") }
                else { out.append("k"); if next == "k" || next == "c" { step = 2 } }
            default: out.append(c)      // b d g k l m n r s t; a following "h" is dropped by the "h" case
            }
            i += step
        }
        return String(out)
    }
}
