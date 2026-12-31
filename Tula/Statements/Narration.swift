import Foundation

/// What a bank wrote beside a payment, "UPI/P2M/434512345678/SWIGGY/Yes Bank/Payment": who was paid, the bank's own number for
/// it, and what kind of payment it was. Every bank packs these its own way, so the parts are told apart by what they look
/// like and not by their place.
nonisolated struct Narration: Equatable, Sendable {
    enum Nature: String, Sendable { case spending, charge, cash, cardBill, ownMoney, incoming }

    let merchant: String?
    let reference: String?
    let nature: Nature

    init(_ text: String, isIncoming: Bool, isCard: Bool) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        reference = Self.reference(in: text)
        nature = isIncoming ? .incoming : Self.nature(of: text, isCard: isCard)
        merchant = switch nature {
        case .cash: "Cash withdrawal"
        case .cardBill: "Card bill"
        case .charge: Self.chargeName(text)
        default: Self.merchant(in: text)
        }
    }

    // MARK: Kind

    private static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }

    private static func nature(of text: String, isCard: Bool) -> Nature {
        if has(#"^(ATW|NWD|EAW|NFS|ATM|AWB|CWDR|CASH ?WDL|ATL)\b|\bATM[ /-]*(CASH|WDL|WD|WITHDRAWAL)|\bCASH (WITHDRAWAL|WDL|PAID|WD)|\bSELF[ -]?(CHQ|CHEQUE|WDL)|\bCARDLESS (CASH|WDL)"#, text) { return .cash }
        if !isCard, has(#"\bCREDIT ?CARD (PAYMENT|BILL|PMT|DUES)|\bCC ?(PAYMENT|BILL ?PAY|BILLPAY|PMT)\b|\bAUTOPAY SI|\bAUTOPAY .*CREDIT ?CARD|\bCC \d{4,6}[X*]+\d{4}|\bBILLDESK ?CC|\bCARD ?BILL\b|\bSBI ?CARDS?\b|\bCREDITCARD\b|\bBIL/INFT/.*CARD|\bBILLPAY DR-.*X{4,}\d{4}"#, text) { return .cardBill }
        // Rent can be paid through the same app.
        if !isCard, has(#"\bCRED(\.CLUB|[ .]CLUB|PAY)|/CRED/"#, text), !has(#"\bRENT\b"#, text) { return .cardBill }
        if has(#"\b(OWN (A/?C|ACCOUNT|FUNDS?)|SELF TRANSFER|TO SELF|FT TO SELF|(AUTO ?)?SWEEP([ -]?(IN|OUT|TRF|TRANSFER))?|FD (BOOKING|BOOKED|THROUGH)|FIXED DEPOSIT|TERM DEPOSIT|TO FD|RD (INSTAL\w*|INSTL|THROUGH)|RECURRING DEPOSIT|TD BOOKING|MOD (TRF|BAL)|PPF (DEPOSIT|TRANSFER)|ADD(ED)? ?MONEY|UPI ?LITE[ -]?(LOAD|TOP ?UP|ADD\w*)|WALLET (LOAD|TOP ?UP))\b|^(NEFT|IMPS|RTGS|FT|INFT|TPT|UPI)\b.*[/-]SELF\b"#, text) { return .ownMoney }
        if has(#"^(FINANCE CHARGE|LATE (FEE|PAYMENT)|ANNUAL FEE|IGST|CGST|SGST|GST\b|JOINING FEE|OVERLIMIT|CASH ADVANCE FEE|FUEL SURCHARGE|INTEREST)|\b(PROCESSING FEE|MARKUP FEE|RENEWAL FEE|MEMBERSHIP FEE)"#, text) { return .charge }
        if !isCard, has(#"\b(CHRGS?|CHGS?|CHARGES?|SMS ALERT|AMB (CHRG|NON)|MIN(IMUM)? BAL|DEBIT CARD (AMC|ANNUAL|FEE|CHARGE)|ANNUAL MAINTENANCE|DCARDFEE\w*|(ATM ?)?CARD AMC|SERVICE TAX|GST ON|CGST|SGST|IGST|INSUFF(ICIENT)? BAL|PENAL|CARD (AMC|FEE)|ACH ?(DEBIT)? ?RETURN|ECS RTN|CHQ (BOOK|RETURN))\b"#, text),
           !has(#"^(UPI|POS|IMPS|NEFT)[/ -]"#, text) { return .charge }
        return .spending
    }

    /// Which fee, with the numbers and dates around it left out.
    private static func chargeName(_ text: String) -> String {
        let words = text.split { " /-:|_".contains($0) }.map(String.init).filter { word in !word.contains(where: \.isNumber) && word.count > 1 }
        return words.isEmpty ? "Bank charges" : tidy(words.prefix(5).joined(separator: " "))
    }

    // MARK: Reference

    /// 12 digits, as every UPI, IMPS and card payment gets, or a transfer's own number.
    private static func reference(in text: String) -> String? {
        // HDFC fills it up to 16 with zeros.
        if let range = text.range(of: #"(?<!\d)(0{4})?[1-9]\d{11}(?!\d)"#, options: .regularExpression) { return String(text[range].suffix(12)) }
        return text.range(of: #"(?<![A-Za-z0-9])[A-Z]{4}[A-Z]?\d{11,17}(?![A-Za-z0-9])|(?<![A-Za-z0-9])N\d{12,15}(?![A-Za-z0-9])"#, options: .regularExpression).map { String(text[$0]) }
    }

    // MARK: Who was paid

    private static let rails: Set = ["upi", "p2m", "p2a", "p2p", "p2v", "p2pm", "dr", "cr", "db", "upiout", "upiin", "upiab", "upiar", "out", "pay", "payment", "paid", "imps", "neft", "rtgs", "mmt", "inft", "inf", "bil", "bpay", "onl", "pos", "pur", "pcd", "vps", "vin", "vsi", "ips", "ecom", "ecm", "dc", "si", "me", "mb", "ib", "tpt", "tfr", "trf", "trfr", "transfer", "to", "by", "from", "wdl", "dep", "ach", "nach", "ecs", "ach d", "ach dr", "achd", "nach dr", "d", "debit", "debit card", "purchase", "ref", "ref no", "txn", "rrn", "utr", "na", "null", "nil", "none", "others", "other", "inb", "iconn", "netbank", "mob", "mobile", "mobile banking", "bank", "ifn", "ift", "rev", "sent", "sent using", "collect", "collect request", "remarks", "no remarks", "mandate", "upi mandate", "autopay", "upi lite", "qr", "payment from ph", "payment from phone", "paid via", "upi payment", "upi transaction", "upi intent", "payvia", "oid", "to transfer", "by transfer", "wdl tfr", "dep tfr", "to debit", "at", "for", "upi p2m", "upi p2a", "upi dr", "neft dr", "imps dr", "prcr", "othpg", "othpos", "sbipg", "sbipos", "pg", "ebr", "payt", "utib", "yesb", "icic", "hdfc", "sbin", "axis", "axl", "ybl", "kkbk", "okaxis", "oksbi", "okicici", "okhdfcbank", "ptys", "ibl", "apl", "clg", "brn", "ift", "ft", "ft imps", "ifo", "card", "credit", "cheque", "chq", "atmcard", "wdl", "sbi", "imp", "p", "via", "achdr", "fdrl", "ppiw", "barb", "punb", "cnrb", "ubin", "idib", "ioba", "indb", "idfb", "ibkl", "mahb", "cbin", "ucba", "sibl", "kvbl", "karb", "ratn", "dbss", "scbl", "airp", "pytm", "jiop", "aubl", "esfb", "ujvn", "bkid"]

    /// What people type beside a payment, and not who got it.
    private static let remarks: Set = ["bill", "bills", "rent", "groceries", "grocery", "dinner", "lunch", "breakfast", "food", "tea", "snacks", "split", "trip", "share", "self", "loan", "gift", "fees", "fee", "salary", "advance", "thanks", "settled", "milk", "medicine", "medicines", "recharge", "travel", "cab", "petrol", "shopping", "expenses", "personal", "misc", "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static func merchant(in text: String) -> String? {
        // "UPI-SWIGGY-SWIGGY@YBL-YESB0YBLUPI-434512345678-UPI", "POS 4160XXXXXX1234 AMAZON".
        var text = text.replacingOccurrences(of: #"(?i)\bTRANSFER (TO|FROM) \d{6,}|\b(CHQ|CHEQUE) (PAID|TRANSFER)( TO)?\b|\bMICR CTS-[A-Z]{2}\b"#, with: "/", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(WDL|DEP|TO|BY) (TFR|TRANSFER)\b[ -]*"#, with: "", options: .regularExpression)
            // A card's number comes before the shop.
            .replacingOccurrences(of: #"^.*?\d{4,9}[Xx*]{4,}\d{4}(?= [A-Za-z])"#, with: "", options: .regularExpression)
        // Payment apps: "Paid to Ravi Stores Transaction ID T26… UTR No. 43…".
        if let match = text.range(of: #"(?i)^(paid to|money sent to|payment to|sent to) .+?(?= (upi )?(transaction|txn) id| utr\b| paid by\b|$)"#, options: .regularExpression) {
            let name = text[match].replacingOccurrences(of: #"(?i)^.*?\bto "#, with: "", options: .regularExpression)
            if name.filter(\.isLetter).count >= 3, !name.contains("/") { return clean(name) }
        }
        // SBI ends with the name after two dashes, when there is one.
        if let dashes = text.range(of: "--"), let name = merchant(in: String(text[dashes.upperBound...])) { return name }
        // Card numbers, terminals and long numbers separate just as a slash does.
        text = text.replacingOccurrences(of: #"\b\d{4,6}[Xx*]{2,}\d{0,4}\b|\b[Xx*]{2,}\d{3,6}\b|\d{9,}|\b\d{6,}\b|\b\d{1,2}:\d{2}(:\d{2})?\b|\b\d{1,2}[-/][A-Za-z0-9]{2,3}[-/]\d{2,4}\b"#, with: "/", options: .regularExpression)
        let parts = text.split { "/|:;,\\".contains($0) }.flatMap { $0.components(separatedBy: "-") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .-_*#()")) }.filter { !$0.isEmpty }
        // "UPI:618612258155:shop@fbpe(AL NOOR CHICKEN)".
        if let range = text.range(of: #"(?<=\()[A-Za-z][A-Za-z .&']{3,}(?=\)?\s*$)"#, options: .regularExpression), text.contains("@") { return clean(String(text[range])) }
        var handle: String?, banks: [String] = [], names: [String] = [], notes: [String] = []
        for part in parts {
            // Behind the address there is only a remark.
            if part.contains("@") {
                handle = Self.name(inAddress: part)
                break
            }
            let name = withoutRails(part)
            guard name.filter(\.isLetter).count >= 3, !isCode(name) else { continue }
            if isBank(name) { banks.append(name) }
            else if name.lowercased().split(separator: " ").allSatisfy({ remarks.contains(String($0)) }) { notes.append(name) }
            else { names.append(name) }
        }
        if let name = names.first ?? handle { return clean(name) }
        return (banks.first ?? notes.first).map(clean)
    }

    /// "apollopharmacy@ybl", "ratnadeep.38211@paytm". Codes that belong to a payment company name nobody.
    private static func name(inAddress address: String) -> String? {
        guard let at = address.firstIndex(of: "@") else { return nil }
        let owner = String(address[..<at])
        guard owner.filter(\.isLetter).count >= 3, !BankMessageParser.isOpaqueMerchantCode(owner) else { return nil }
        let words = owner.split { ".-_".contains($0) || $0.isNumber }.map(String.init).filter { !["bharatpe", "getepay", "paytmqr", "rzp", "payu", "pay", "web", "cashfree"].contains($0.lowercased()) }
        return words.contains { $0.count >= 3 } ? words.filter { $0.count > 1 }.joined(separator: " ") : nil
    }

    /// "POS AMAZON" is Amazon: the way it was paid comes before the name, and "IND" or a city after it.
    private static func withoutRails(_ part: String) -> String {
        if rails.contains(part.lowercased()) { return "" }
        var words = part.split(separator: " ").map(String.init)
        while words.count > 1, let first = words.first?.lowercased().trimmingCharacters(in: .punctuationCharacters), rails.contains(first) || isCode(words[0]) { words.removeFirst() }
        return words.count == 1 && rails.contains(words[0].lowercased()) ? "" : words.joined(separator: " ")
    }

    /// "YESB0YBLUPI", "HDFC0001234", "S1ANHD12": a branch or a machine.
    private static func isCode(_ part: String) -> Bool {
        if part.range(of: #"^[A-Za-z]{4}0[A-Za-z0-9]{5,7}$"#, options: .regularExpression) != nil { return true }
        return !part.contains(" ") && part.count >= 5 && part.filter(\.isNumber).count >= 3
    }

    private static func isBank(_ name: String) -> Bool {
        let lower = name.lowercased()
        return has(#"\bbank\b|\bbank ?(ltd|limited)?$"#, lower) || (BankNames.banks(in: lower).count == 1 && lower.split(separator: " ").count <= 2)
    }

    private static func clean(_ name: String) -> String { tidy(BankMessageParser.normalizeMerchant(name)) }

    /// Banks write names in capitals.
    private static func tidy(_ name: String) -> String { name == name.uppercased() && !BankMessageParser.isOpaqueMerchantCode(name) ? name.capitalized(with: Locale(identifier: "en_IN")) : name }
}
