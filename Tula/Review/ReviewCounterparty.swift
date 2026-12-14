import Foundation

/// Who an expense was paid to, as far as the review queue cares.
///
/// Bank alerts name the payee in three very different ways, and each needs
/// different handling:
/// - a merchant name ("N R Medicals") — readable, categorise normally;
/// - a payment-app QR code ("MLDVOGGQA") — unreadable but stable per shop,
///   so it still groups repeat visits and still works as a rule pattern;
/// - a person ("Kaavuri Gopi") — a transfer more often than a purchase.
///
/// `key` is the lowercased payee with the "UPI" rail prefix removed. It is
/// what groups rows and what a learned `MerchantRule` matches on.
struct ReviewCounterparty: Hashable {
    enum Kind: Hashable {
        case merchant, code, person
    }

    let key: String
    let kind: Kind
    let title: String
    /// Secondary label: the raw code for `.code`, else nil.
    let detail: String?

    /// Whether categorising this payee should teach a rule for it.
    ///
    /// Not for people: paying a friend for lunch once says nothing about the
    /// next payment to them. Not for short keys either, which would match
    /// unrelated merchants by substring.
    var canLearnRule: Bool { kind != .person && key.count >= 4 }

    init?(merchant raw: String?) {
        guard let raw else { return nil }
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        // Rows stored before the parser learned to drop it read "Upi Mldvoggqa".
        while words.count > 1, words[0].lowercased() == "upi" {
            words.removeFirst()
        }
        guard !words.isEmpty else { return nil }

        let joined = words.joined(separator: " ")
        key = joined.lowercased()
        if words.count == 1, BankMessageParser.isOpaqueMerchantCode(joined) {
            kind = .code
            title = "UPI merchant"
            detail = joined.uppercased()
        } else if Self.looksLikePerson(words) {
            kind = .person
            title = words.map(\.capitalized).joined(separator: " ")
            detail = nil
        } else {
            kind = .merchant
            title = joined
            detail = nil
        }
    }

    // MARK: - Person detection

    /// Two or three plain words, no business vocabulary, no known brand.
    ///
    /// Tuned for precision: a shop misread as a person only lands in the
    /// People section, where it can still be categorised like anything else.
    static func looksLikePerson(_ words: [String]) -> Bool {
        guard (2...3).contains(words.count) else { return false }
        let lowered = words.map { $0.lowercased() }
        guard lowered.allSatisfy({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }),
              lowered.filter({ $0.count >= 3 }).count >= 2,
              !lowered.contains(where: businessWords.contains)
        else { return false }

        let padded = " " + lowered.joined(separator: " ") + " "
        return !ReceiptMeta.knownMerchantCategories.keys.contains { brand in
            brand.count >= 4 && padded.contains(" \(brand) ")
        }
    }

    private static let businessWords: Set<String> = [
        "medical", "medicals", "pharmacy", "pharma", "chemist", "chemists", "clinic",
        "hospital", "diagnostics", "lab", "labs", "mart", "store", "stores", "shop",
        "shoppe", "super", "supermarket", "bazaar", "bazar", "mall", "kirana",
        "provisions", "general", "traders", "trading", "enterprise", "enterprises",
        "agency", "agencies", "industries", "retail", "ventures", "associates",
        "brothers", "sons", "co", "company", "corporation", "corp", "pvt", "ltd",
        "limited", "llp", "india", "international", "global", "services", "service",
        "solutions", "tech", "technologies", "digital", "communications",
        "restaurant", "hotel", "hotels", "cafe", "bakery", "bakers", "sweets",
        "foods", "food", "kitchen", "tiffins", "tiffin", "mess", "dhaba", "bar",
        "juice", "tea", "coffee", "stall", "point", "corner", "centre", "center",
        "house", "world", "hub", "express", "fresh", "dairy", "milk", "fruits",
        "vegetables", "chicken", "mutton", "meat", "fish", "motors", "auto",
        "automobiles", "fuel", "fuels", "petroleum", "filling", "station",
        "travels", "tours", "mobile", "mobiles", "electronics", "electricals",
        "hardware", "textiles", "garments", "fashion", "jewellers", "jewellery",
        "opticals", "salon", "parlour", "studio", "academy", "school", "college",
        "institute", "cinemas", "bank", "finance", "pay", "payments", "recharge",
        "wallet", "merchant", "online",
    ]
}
