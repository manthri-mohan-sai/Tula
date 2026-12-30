import CryptoKit
import Foundation
import SwiftData

/// First-launch seed data + ongoing default-rule installer. Populates:
/// - 17 sensible default categories with icons + colors
/// - 2 default accounts (Bank, Cash) — credit cards and wallets are
///   user-added since they vary per person
/// - ~500 merchant rules covering Indian and global merchants/items
///
/// **Two entry points:**
/// 1. `installIfNeeded` — first-launch only (gated by empty Category fetch).
///    Installs categories, accounts, and the full merchant-rule table.
/// 2. `installMissingDefaultMerchantRules` — runs every launch. Idempotent.
///    Adds new default categories once (see `categoriesVersion`), adds any
///    rules from the table that don't yet exist in the database, and moves
///    default rules to the category the table now names, so existing users
///    get new categorisation when the app updates.
enum SeedData {

    static func installIfNeeded(into context: ModelContext) {
        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        guard existing.isEmpty else { return }

        let categories = installCategories(into: context)
        // Accounts are created by the user during onboarding (page 3),
        // so we no longer seed defaults here to avoid duplicates.
        installMerchantRules(into: context, categories: categories)
        UserDefaults.standard.set(categoriesVersion, forKey: categoriesVersionKey)

        context.safeSave()
    }

    /// Idempotent installer that adds any default rules missing from the DB.
    /// Run on every app launch — cheap (one fetch + a set diff). Lets us ship
    /// new default categorizations to existing users without database migrations.
    nonisolated static func installMissingDefaultMerchantRules(into context: ModelContext, defaults: UserDefaults = .standard,
                                                               ledger: SyncLedger = .load()) {
        installMissingDefaultCategories(into: context, defaults: defaults, ledger: ledger)

        // Need category map by name to attach rules. Names can repeat (a
        // synced duplicate): pick the same one on every phone, or rules would
        // flip between them. The default's stable id, else the smallest id.
        guard let allCategories = try? context.fetch(FetchDescriptor<Category>()),
              !allCategories.isEmpty else { return }
        let categoryMap = Dictionary(grouping: allCategories, by: \.name).mapValues { same in
            same.first { $0.id == stableCategoryID($0.name) }
                ?? same.min { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() }!
        }

        let allRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        var changed = removeDuplicateDefaultRules(allRules, in: context)

        // Default rules only. Don't touch user-defined rules — those represent
        // the user's own learning and must be respected even if they conflict
        // with a default rule we ship.
        let live = allRules.filter { !$0.isDeleted }
        let existingDefaults = live.filter { !$0.isUserDefined }
        let existingByPattern = Dictionary(existingDefaults.map { ($0.pattern, $0) }, uniquingKeysWith: { first, _ in first })
        let anyPattern = Set(live.map(\.pattern))

        // Each default is offered once per install: one the user deleted (here,
        // or on another phone via sync) isn't brought back. The first run of this
        // counts every rule present as offered, since earlier versions re-added
        // any missing default on every launch.
        var offered = Set(defaults.stringArray(forKey: offeredRulesKey) ?? Array(anyPattern))

        for rule in defaultMerchantRules {
            guard let cat = categoryMap[rule.categoryName] else { continue }
            if let existing = existingByPattern[rule.pattern] {
                // The table moved this pattern (petrol: Transport → Fuel).
                if existing.category?.persistentModelID != cat.persistentModelID {
                    existing.category = cat
                    changed += 1
                }
            } else if !offered.contains(rule.pattern), !anyPattern.contains(rule.pattern) {
                offered.insert(rule.pattern)
                let id = StableID.merchantRule(rule.pattern)
                // Already deleted on another phone (sync's ledger), or here from it: leave it be.
                var byID = FetchDescriptor<MerchantRule>(predicate: #Predicate { $0.id == id })
                byID.fetchLimit = 1
                if ledger.entries[id.uuidString.lowercased()]?.deleted == true
                    || ((try? context.fetchCount(byID)) ?? 0) > 0 { continue }
                let new = MerchantRule(pattern: rule.pattern, category: cat, isUserDefined: false)
                new.id = id
                context.insert(new)
                changed += 1
            }
        }
        defaults.set(Array(offered), forKey: offeredRulesKey)

        if changed > 0 {
            context.safeSave()
        }
    }

    private nonisolated static let offeredRulesKey = "seed.merchantRules.offered"

    /// Before stable ids each phone seeded its own copy of every default rule,
    /// so synced phones hold two. Keep the earliest created (ties: smallest id),
    /// which syncs, so every phone keeps the same one; the deletes sync too.
    /// Idempotent: with one rule per pattern it changes nothing.
    private nonisolated static func removeDuplicateDefaultRules(_ rules: [MerchantRule], in context: ModelContext) -> Int {
        var removed = 0
        for (_, same) in Dictionary(grouping: rules.filter { !$0.isUserDefined }, by: \.pattern) where same.count > 1 {
            let sorted = same.sorted {
                $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt
                    : $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased()
            }
            for dupe in sorted.dropFirst() {
                context.delete(dupe)
                removed += 1
            }
        }
        return removed
    }

    // MARK: Category versions

    /// Bumped when the default category list grows. Each new category is
    /// added once; one the user later deletes isn't brought back.
    nonisolated static let categoriesVersion = 3
    nonisolated static let categoriesVersionKey = "seed.categoriesVersion"

    /// Categories added after the first release, by the version that added them.
    nonisolated private static let addedCategories: [Int: [String]] = [
        2: ["Fuel", "Subscriptions", "Insurance", "Gifts & Donations"],
        3: ["Investments"],
    ]

    /// Adds default categories introduced since this install last checked,
    /// skipping any the user already has under the same name.
    nonisolated static func installMissingDefaultCategories(into context: ModelContext, defaults: UserDefaults = .standard,
                                                            ledger: SyncLedger = .load()) {
        let installed = defaults.integer(forKey: categoriesVersionKey)
        guard installed < categoriesVersion else { return }
        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        // Before first launch has seeded anything there is nothing to add to.
        guard !existing.isEmpty else { return }

        let names = Set(existing.map { $0.name.lowercased() })
        let ids = Set(existing.map(\.id))
        var nextOrder = (existing.map(\.sortOrder).max() ?? 0) + 1
        let wanted = addedCategories.filter { $0.key > max(installed, 1) }.flatMap(\.value)
        for def in defaultCategories where wanted.contains(def.name) {
            let id = stableCategoryID(def.name)
            // Deleted on another phone (sync's ledger): leave it be.
            guard !names.contains(def.name.lowercased()), !ids.contains(id),
                  ledger.entries[id.uuidString.lowercased()]?.deleted != true else { continue }
            let cat = Category(name: def.name, iconKey: def.icon, colorHex: def.color, sortOrder: nextOrder)
            cat.id = id
            context.insert(cat)
            nextOrder += 1
        }
        context.safeSave()
        defaults.set(categoriesVersion, forKey: categoriesVersionKey)
    }

    /// The same id on every device for a default category, so two synced
    /// phones adding "Fuel" on their own end up with one category, not two.
    /// SHA-256 of a fixed prefix and the lowercased name, shaped as a version 5
    /// style UUID. Android computes the same value (SeedCategories.stableId).
    nonisolated static func stableCategoryID(_ name: String) -> UUID { StableID.category(name) }

    // MARK: Categories

    /// The default list, in display order: alphabetical with Other last (new installs only;
    /// existing users keep their own order). Icon keys must exist in Android's
    /// IconCatalog too (SF Symbol names are stored as-is and synced).
    nonisolated static let defaultCategories: [(name: String, icon: String, color: String)] = [
        ("Bills & Utilities", "bolt.fill",                   "#FFD43B"),
        ("Education",         "book.fill",                   "#20C997"),
        ("Entertainment",     "popcorn.fill",                "#9775FA"),
        ("Food",              "fork.knife",                  "#FF6B6B"),
        ("Fuel",              "fuelpump.fill",               "#FD7E14"),
        ("Gifts & Donations", "gift.fill",                   "#E64980"),
        ("Groceries",         "cart.fill",                   "#51CF66"),
        ("Health",            "cross.case.fill",             "#FF8787"),
        ("Insurance",         "shield.fill",                 "#15AABF"),
        ("Investments",       "chart.line.uptrend.xyaxis",   "#12B886"),
        ("Personal Care",     "drop.fill",                   "#CC5DE8"),
        ("Rent",              "house.fill",                  "#A18072"),
        ("Repayment",         "arrow.uturn.left",            "#4DABF7"),
        ("Shopping",          "bag.fill",                    "#F783AC"),
        ("Subscriptions",     "arrow.clockwise.circle.fill", "#845EF7"),
        ("Transport",         "car.fill",                    "#339AF0"),
        ("Travel",            "airplane",                    "#22B8CF"),
        ("Other",             "ellipsis.circle.fill",        "#868E96"),
    ]

    private static func installCategories(into context: ModelContext) -> [String: Category] {
        var map: [String: Category] = [:]
        for (index, def) in defaultCategories.enumerated() {
            let cat = Category(name: def.name, iconKey: def.icon,
                               colorHex: def.color, sortOrder: index)
            cat.id = stableCategoryID(def.name)
            context.insert(cat)
            map[def.name] = cat
        }
        return map
    }

    // MARK: Merchant Rules

    private static func installMerchantRules(into context: ModelContext,
                                              categories: [String: Category]) {
        for rule in defaultMerchantRules {
            guard let cat = categories[rule.categoryName] else { continue }
            let new = MerchantRule(pattern: rule.pattern, category: cat, isUserDefined: false)
            new.id = StableID.merchantRule(rule.pattern)
            context.insert(new)
        }
        UserDefaults.standard.set(defaultMerchantRules.map(\.pattern), forKey: offeredRulesKey)
    }

    // MARK: Default rules table
    //
    // Single source of truth for default merchant→category mappings.
    // Used by both first-install AND the idempotent installer that runs
    // on every launch.
    //
    // Patterns are lowercased substrings, matched case-insensitively against
    // the merchant field. The parser's fuzzy matcher (in ExpenseParser)
    // normalizes whitespace and accepts small edit-distance variations,
    // so "icecream" matches "ice cream", "swigy" matches "swiggy", etc.
    //
    // Order doesn't affect matching (first found wins per launch), but
    // categorization helps maintenance.
    nonisolated static let defaultMerchantRules: [(pattern: String, categoryName: String)] = [

        // ── FOOD: Delivery apps ──────────────────────────────────────
        ("swiggy", "Food"), ("zomato", "Food"), ("dunzo", "Food"),
        ("eatsure", "Food"), ("eat sure", "Food"), ("faasos", "Food"),
        ("box8", "Food"), ("freshmenu", "Food"), ("fresh menu", "Food"),
        ("eatfit", "Food"), ("eat fit", "Food"), ("behrouz", "Food"),
        ("ovenstory", "Food"), ("mojo pizza", "Food"), ("lunchbox", "Food"),
        ("rebel foods", "Food"),

        // ── FOOD: Global QSR ─────────────────────────────────────────
        ("mcdonald", "Food"), ("mcdonalds", "Food"), ("kfc", "Food"),
        ("dominos", "Food"), ("domino's", "Food"), ("pizza hut", "Food"),
        ("pizzahut", "Food"), ("subway", "Food"), ("burger king", "Food"),
        ("burgerking", "Food"), ("taco bell", "Food"), ("wendys", "Food"),
        ("wendy's", "Food"), ("popeyes", "Food"), ("chipotle", "Food"),

        // ── FOOD: Indian chains ──────────────────────────────────────
        ("haldiram", "Food"), ("bikanervala", "Food"),
        ("saravana bhavan", "Food"), ("sagar ratna", "Food"),
        ("paradise", "Food"), ("empire", "Food"),
        ("punjabi by nature", "Food"), ("karim", "Food"),
        ("barbeque nation", "Food"), ("bbq nation", "Food"),
        ("absolute barbecue", "Food"), ("mainland china", "Food"),
        ("oh calcutta", "Food"), ("copper chimney", "Food"),
        ("rajdhani", "Food"), ("chai point", "Food"), ("chayos", "Food"),
        ("chai sutta", "Food"), ("chai sutta bar", "Food"),
        ("wow momo", "Food"), ("wow momos", "Food"),
        ("nik baker", "Food"), ("theobroma", "Food"), ("monginis", "Food"),

        // ── FOOD: Coffee ─────────────────────────────────────────────
        ("starbucks", "Food"), ("ccd", "Food"), ("cafe coffee day", "Food"),
        ("blue tokai", "Food"), ("third wave", "Food"), ("barista", "Food"),
        ("costa coffee", "Food"), ("tim hortons", "Food"),
        ("dunkin", "Food"), ("dunkin donuts", "Food"),
        ("subko", "Food"), ("araku", "Food"),

        // ── FOOD: North Indian ───────────────────────────────────────
        ("biryani", "Food"), ("biriyani", "Food"), ("butter chicken", "Food"),
        ("dal makhani", "Food"), ("paneer tikka", "Food"), ("tikka", "Food"),
        ("kebab", "Food"), ("seekh", "Food"), ("tandoori", "Food"),
        ("chole", "Food"), ("chole bhature", "Food"), ("bhature", "Food"),
        ("rajma", "Food"), ("kadhi", "Food"), ("sabzi", "Food"),
        ("subzi", "Food"), ("paneer", "Food"), ("paratha", "Food"),
        ("naan", "Food"), ("kulcha", "Food"), ("roti", "Food"),
        ("malai kofta", "Food"), ("shahi paneer", "Food"),
        ("kadai paneer", "Food"), ("aloo gobi", "Food"),
        ("aloo paratha", "Food"), ("paneer paratha", "Food"),

        // ── FOOD: South Indian ───────────────────────────────────────
        ("dosa", "Food"), ("masala dosa", "Food"), ("idli", "Food"),
        ("vada", "Food"), ("medu vada", "Food"), ("sambar", "Food"),
        ("rasam", "Food"), ("upma", "Food"), ("pongal", "Food"),
        ("uttapam", "Food"), ("appam", "Food"), ("puttu", "Food"),
        ("kerala parotta", "Food"), ("rava idli", "Food"),
        ("set dosa", "Food"), ("ghee roast", "Food"),

        // ── FOOD: Street food ────────────────────────────────────────
        ("samosa", "Food"), ("kachori", "Food"), ("pav bhaji", "Food"),
        ("vada pav", "Food"), ("dabeli", "Food"), ("golgappa", "Food"),
        ("panipuri", "Food"), ("pani puri", "Food"), ("bhel", "Food"),
        ("bhel puri", "Food"), ("sev puri", "Food"), ("chaat", "Food"),
        ("aloo tikki", "Food"), ("kathi roll", "Food"), ("frankie", "Food"),
        ("momos", "Food"), ("momo", "Food"), ("puri", "Food"),

        // ── FOOD: Sweets / desserts ──────────────────────────────────
        ("ice cream", "Food"), ("icecream", "Food"), ("ice-cream", "Food"),
        ("kulfi", "Food"), ("gulab jamun", "Food"), ("jalebi", "Food"),
        ("rasgulla", "Food"), ("rasmalai", "Food"), ("ras malai", "Food"),
        ("sandesh", "Food"), ("kheer", "Food"), ("halwa", "Food"),
        ("ladoo", "Food"), ("laddu", "Food"), ("barfi", "Food"),
        ("burfi", "Food"), ("mithai", "Food"), ("sweets", "Food"),
        ("dessert", "Food"), ("cake", "Food"), ("pastry", "Food"),
        ("donut", "Food"), ("doughnut", "Food"), ("brownie", "Food"),
        ("cookie", "Food"), ("waffle", "Food"), ("baskin robbins", "Food"),
        ("baskin", "Food"), ("naturals ice cream", "Food"),
        ("cream stone", "Food"), ("amul", "Food"), ("kwality walls", "Food"),
        ("havmor", "Food"), ("mother dairy", "Food"),

        // ── FOOD: Indo-Chinese & global ──────────────────────────────
        ("chowmein", "Food"), ("chow mein", "Food"), ("manchurian", "Food"),
        ("fried rice", "Food"), ("hakka noodles", "Food"), ("noodles", "Food"),
        ("ramen", "Food"), ("sushi", "Food"), ("pasta", "Food"),
        ("pizza", "Food"), ("burger", "Food"), ("sandwich", "Food"),
        ("wrap", "Food"), ("salad", "Food"), ("bowl", "Food"),
        ("thali", "Food"), ("meals", "Food"),

        // ── FOOD: Quick noodles ──────────────────────────────────────
        ("maggi", "Food"), ("maggie", "Food"), ("yippee", "Food"),
        ("top ramen", "Food"), ("knorr", "Food"), ("cup noodles", "Food"),

        // ── FOOD: Beverages (non-alcoholic) ──────────────────────────
        ("chai", "Food"), ("tea", "Food"), ("coffee", "Food"),
        ("latte", "Food"), ("cappuccino", "Food"), ("espresso", "Food"),
        ("americano", "Food"), ("lassi", "Food"), ("buttermilk", "Food"),
        ("chaas", "Food"), ("juice", "Food"), ("smoothie", "Food"),
        ("milkshake", "Food"), ("shake", "Food"), ("coca cola", "Food"),
        ("cocacola", "Food"), ("pepsi", "Food"), ("sprite", "Food"),
        ("fanta", "Food"), ("thums up", "Food"), ("mountain dew", "Food"),
        ("limca", "Food"), ("frooti", "Food"), ("maaza", "Food"),
        ("red bull", "Food"), ("monster", "Food"), ("redbull", "Food"),
        ("appy fizz", "Food"), ("paper boat", "Food"),

        // ── FOOD: Proteins (generic) ─────────────────────────────────
        ("chicken", "Food"), ("mutton", "Food"), ("fish", "Food"),
        ("prawn", "Food"), ("egg", "Food"), ("omelette", "Food"),
        ("omelet", "Food"), ("bacon", "Food"),

        // ── FOOD: Meal occasions ─────────────────────────────────────
        ("breakfast", "Food"), ("brunch", "Food"), ("lunch", "Food"),
        ("dinner", "Food"), ("supper", "Food"), ("snack", "Food"),
        ("snacks", "Food"), ("food", "Food"), ("meal", "Food"),
        ("dining", "Food"), ("restaurant", "Food"), ("cafe", "Food"),
        ("bakery", "Food"), ("dhaba", "Food"), ("canteen", "Food"),
        ("mess", "Food"), ("tiffin", "Food"),

        // ── GROCERIES: Quick commerce & supermarkets ─────────────────
        ("blinkit", "Groceries"), ("zepto", "Groceries"),
        ("instamart", "Groceries"), ("swiggy instamart", "Groceries"),
        ("bigbasket", "Groceries"), ("big basket", "Groceries"),
        ("bb daily", "Groceries"), ("dmart", "Groceries"),
        ("d-mart", "Groceries"), ("d mart", "Groceries"),
        ("more retail", "Groceries"), ("reliance fresh", "Groceries"),
        ("reliance smart", "Groceries"), ("nature's basket", "Groceries"),
        ("natures basket", "Groceries"), ("spencer", "Groceries"),
        ("spencer's", "Groceries"), ("star bazaar", "Groceries"),
        ("jiomart", "Groceries"), ("jio mart", "Groceries"),
        ("country delight", "Groceries"), ("milk basket", "Groceries"),
        ("milkbasket", "Groceries"), ("supr daily", "Groceries"),
        ("suprdaily", "Groceries"), ("daily ninja", "Groceries"),
        ("dailyninja", "Groceries"), ("licious", "Groceries"),
        ("freshtohome", "Groceries"), ("fresh to home", "Groceries"),
        ("tendercuts", "Groceries"), ("zappfresh", "Groceries"),
        ("otipy", "Groceries"), ("milkmate", "Groceries"),
        ("farmlink", "Groceries"),

        // ── GROCERIES: Generic items ─────────────────────────────────
        ("groceries", "Groceries"), ("grocery", "Groceries"),
        ("vegetables", "Groceries"), ("veggies", "Groceries"),
        ("fruits", "Groceries"), ("milk", "Groceries"),
        ("bread", "Groceries"), ("eggs", "Groceries"),
        ("rice", "Groceries"), ("atta", "Groceries"),
        ("flour", "Groceries"), ("dal", "Groceries"),
        ("oil", "Groceries"), ("ghee", "Groceries"),
        ("masala", "Groceries"), ("spices", "Groceries"),
        ("salt", "Groceries"), ("sugar", "Groceries"),
        ("kirana", "Groceries"), ("supermarket", "Groceries"),

        // ── TRANSPORT: Rideshare ─────────────────────────────────────
        ("uber", "Transport"), ("ola", "Transport"), ("rapido", "Transport"),
        ("lyft", "Transport"), ("blablacar", "Transport"),
        ("bla bla car", "Transport"), ("quick ride", "Transport"),
        ("quickride", "Transport"),

        // ── TRANSPORT: Public ────────────────────────────────────────
        ("metro", "Transport"), ("bus", "Transport"), ("train", "Transport"),
        ("local", "Transport"), ("auto", "Transport"), ("rickshaw", "Transport"),
        ("cab", "Transport"), ("taxi", "Transport"),

        // ── TRANSPORT: Booking ───────────────────────────────────────
        ("irctc", "Transport"), ("redbus", "Transport"),
        ("red bus", "Transport"), ("abhibus", "Transport"),
        ("ksrtc", "Transport"), ("msrtc", "Transport"),
        ("apsrtc", "Transport"), ("tsrtc", "Transport"),

        // ── TRANSPORT: Airlines ──────────────────────────────────────
        ("indigo", "Transport"), ("vistara", "Transport"),
        ("air india", "Transport"), ("airindia", "Transport"),
        ("spicejet", "Transport"), ("spice jet", "Transport"),
        ("akasa", "Transport"), ("akasa air", "Transport"),
        ("go air", "Transport"), ("goair", "Transport"),
        ("go first", "Transport"), ("gofirst", "Transport"),
        ("emirates", "Transport"), ("singapore airlines", "Transport"),
        ("etihad", "Transport"), ("lufthansa", "Transport"),
        ("qatar airways", "Transport"), ("british airways", "Transport"),
        ("united airlines", "Transport"), ("american airlines", "Transport"),
        ("delta airlines", "Transport"), ("klm", "Transport"),
        ("air france", "Transport"), ("turkish airlines", "Transport"),
        ("cathay pacific", "Transport"), ("thai airways", "Transport"),

        // ── FUEL ─────────────────────────────────────────────────────
        ("petrol", "Fuel"), ("diesel", "Fuel"), ("fuel", "Fuel"),
        ("gas station", "Fuel"), ("petrol pump", "Fuel"),
        ("hp petrol", "Fuel"), ("iocl", "Fuel"),
        ("bpcl", "Fuel"), ("indian oil", "Fuel"),
        ("indianoil", "Fuel"), ("shell petrol", "Fuel"),
        ("essar", "Fuel"), ("nayara", "Fuel"),
        ("reliance petrol", "Fuel"), ("hpcl", "Fuel"),
        ("hindustan petroleum", "Fuel"), ("bharat petroleum", "Fuel"),
        ("jio bp", "Fuel"), ("jio-bp", "Fuel"), ("filling station", "Fuel"),
        ("cng", "Fuel"), ("ev charging", "Fuel"),

        // ── TRANSPORT: Tolls & parking ───────────────────────────────
        ("fastag", "Transport"), ("toll", "Transport"),
        ("parking", "Transport"), ("park+", "Transport"),
        ("getmyparking", "Transport"),

        // ── TRANSPORT: Vehicle services ──────────────────────────────
        ("servicing", "Transport"), ("car service", "Transport"),
        ("bike service", "Transport"), ("puc", "Transport"),
        ("rto", "Transport"),

        // ── SHOPPING: Online marketplaces ────────────────────────────
        ("amazon", "Shopping"), ("flipkart", "Shopping"), ("myntra", "Shopping"),
        ("ajio", "Shopping"), ("nykaa", "Shopping"),
        ("nykaa fashion", "Shopping"), ("meesho", "Shopping"),
        ("tata cliq", "Shopping"), ("tatacliq", "Shopping"),
        ("tata neu", "Shopping"), ("tataneu", "Shopping"),
        ("snapdeal", "Shopping"), ("paytm mall", "Shopping"),
        ("jabong", "Shopping"), ("limeroad", "Shopping"),
        ("firstcry", "Shopping"), ("first cry", "Shopping"),
        ("shopclues", "Shopping"), ("club factory", "Shopping"),
        ("shein", "Shopping"), ("urbanic", "Shopping"),
        ("zivame", "Shopping"), ("clovia", "Shopping"),

        // ── SHOPPING: Fashion brands ─────────────────────────────────
        ("zara", "Shopping"), ("h&m", "Shopping"), ("hm india", "Shopping"),
        ("uniqlo", "Shopping"), ("levis", "Shopping"), ("levi's", "Shopping"),
        ("gap", "Shopping"), ("forever 21", "Shopping"),
        ("forever21", "Shopping"), ("mango", "Shopping"),
        ("only", "Shopping"), ("vero moda", "Shopping"),
        ("jack jones", "Shopping"), ("jack & jones", "Shopping"),
        ("us polo", "Shopping"), ("us polo assn", "Shopping"),
        ("tommy hilfiger", "Shopping"), ("calvin klein", "Shopping"),
        ("ralph lauren", "Shopping"), ("polo ralph", "Shopping"),
        ("allen solly", "Shopping"), ("van heusen", "Shopping"),
        ("peter england", "Shopping"), ("louis philippe", "Shopping"),
        ("arrow", "Shopping"), ("park avenue", "Shopping"),

        // ── SHOPPING: Department stores ──────────────────────────────
        ("lifestyle", "Shopping"), ("max", "Shopping"),
        ("pantaloons", "Shopping"), ("westside", "Shopping"),
        ("fbb", "Shopping"), ("big bazaar", "Shopping"),
        ("reliance trends", "Shopping"), ("shoppers stop", "Shopping"),
        ("shopper stop", "Shopping"), ("central", "Shopping"),
        ("brand factory", "Shopping"), ("globus", "Shopping"),

        // ── SHOPPING: Electronics ────────────────────────────────────
        ("croma", "Shopping"), ("reliance digital", "Shopping"),
        ("vijay sales", "Shopping"), ("sangeetha", "Shopping"),
        ("poorvika", "Shopping"), ("lot mobile", "Shopping"),
        ("oneplus", "Shopping"), ("samsung", "Shopping"),
        ("apple store", "Shopping"), ("mi store", "Shopping"),
        ("mi.com", "Shopping"), ("xiaomi", "Shopping"),
        ("realme", "Shopping"), ("oppo", "Shopping"), ("vivo", "Shopping"),
        ("nothing", "Shopping"), ("motorola", "Shopping"),
        ("boat", "Shopping"), ("noise", "Shopping"), ("sony", "Shopping"),
        ("lg", "Shopping"), ("philips", "Shopping"), ("bose", "Shopping"),
        ("jbl", "Shopping"), ("logitech", "Shopping"),
        ("hp store", "Shopping"), ("dell", "Shopping"),
        ("lenovo", "Shopping"), ("asus", "Shopping"), ("acer", "Shopping"),

        // ── SHOPPING: Home / furniture ───────────────────────────────
        ("ikea", "Shopping"), ("urban ladder", "Shopping"),
        ("urbanladder", "Shopping"), ("pepperfry", "Shopping"),
        ("hometown", "Shopping"), ("home centre", "Shopping"),
        ("fabindia", "Shopping"), ("fab india", "Shopping"),
        ("godrej interio", "Shopping"), ("nilkamal", "Shopping"),
        ("home stop", "Shopping"), ("homestop", "Shopping"),

        // ── SHOPPING: Sports & shoes ─────────────────────────────────
        ("decathlon", "Shopping"), ("nike", "Shopping"),
        ("adidas", "Shopping"), ("puma", "Shopping"),
        ("reebok", "Shopping"), ("under armour", "Shopping"),
        ("skechers", "Shopping"), ("new balance", "Shopping"),
        ("asics", "Shopping"), ("woodland", "Shopping"),
        ("bata", "Shopping"), ("liberty", "Shopping"),
        ("crocs", "Shopping"), ("metro shoes", "Shopping"),

        // ── SHOPPING: Beauty & personal care brands ──────────────────
        ("nykaa beauty", "Shopping"), ("mac cosmetics", "Shopping"),
        ("sephora", "Shopping"), ("the body shop", "Shopping"),
        ("body shop", "Shopping"), ("forest essentials", "Shopping"),
        ("kiehl", "Shopping"), ("lakme", "Shopping"),
        ("loreal", "Shopping"), ("l'oreal", "Shopping"),
        ("maybelline", "Shopping"), ("mamaearth", "Shopping"),
        ("mama earth", "Shopping"), ("plum", "Shopping"),
        ("wow skin", "Shopping"), ("the man company", "Shopping"),
        ("beardo", "Shopping"), ("bombay shaving", "Shopping"),
        ("ustraa", "Shopping"), ("biotique", "Shopping"),

        // ── SHOPPING: Generic ────────────────────────────────────────
        ("shopping", "Shopping"), ("clothes", "Shopping"),
        ("clothing", "Shopping"), ("shoes", "Shopping"), ("bag", "Shopping"),
        ("watch", "Shopping"), ("jewellery", "Shopping"),
        ("jewelry", "Shopping"), ("accessories", "Shopping"),

        // ── SUBSCRIPTIONS: Video streaming ───────────────────────────
        ("netflix", "Subscriptions"), ("prime video", "Subscriptions"),
        ("primevideo", "Subscriptions"), ("amazon prime", "Subscriptions"),
        ("hotstar", "Subscriptions"), ("disney+", "Subscriptions"),
        ("disney plus", "Subscriptions"), ("jio cinema", "Subscriptions"),
        ("jiocinema", "Subscriptions"), ("zee5", "Subscriptions"),
        ("sony liv", "Subscriptions"), ("sonyliv", "Subscriptions"),
        ("voot", "Subscriptions"), ("mx player", "Subscriptions"),
        ("alt balaji", "Subscriptions"), ("altbalaji", "Subscriptions"),
        ("hoichoi", "Subscriptions"), ("eros now", "Subscriptions"),
        ("erosnow", "Subscriptions"), ("apple tv", "Subscriptions"),
        ("appletv", "Subscriptions"), ("youtube premium", "Subscriptions"),
        ("youtube", "Subscriptions"),

        // ── SUBSCRIPTIONS: Music ─────────────────────────────────────
        ("spotify", "Subscriptions"), ("apple music", "Subscriptions"),
        ("amazon music", "Subscriptions"), ("gaana", "Subscriptions"),
        ("jiosaavn", "Subscriptions"), ("jio saavn", "Subscriptions"),
        ("saavn", "Subscriptions"), ("wynk", "Subscriptions"),
        ("youtube music", "Subscriptions"), ("tidal", "Subscriptions"),

        // ── ENTERTAINMENT: Cinema ────────────────────────────────────
        ("bookmyshow", "Entertainment"), ("book my show", "Entertainment"),
        ("paytm insider", "Entertainment"), ("insider.in", "Entertainment"),
        ("district", "Entertainment"), ("pvr", "Entertainment"),
        ("inox", "Entertainment"), ("cinepolis", "Entertainment"),
        ("cinepolis india", "Entertainment"), ("movie ticket", "Entertainment"),
        ("movie", "Entertainment"), ("cinema", "Entertainment"),
        ("theatre", "Entertainment"), ("theater", "Entertainment"),
        ("concert", "Entertainment"), ("show", "Entertainment"),
        ("play", "Entertainment"),

        // ── ENTERTAINMENT: Gaming ────────────────────────────────────
        ("playstation", "Entertainment"), ("ps5", "Entertainment"),
        ("ps4", "Entertainment"), ("xbox", "Entertainment"),
        ("nintendo", "Entertainment"), ("steam", "Entertainment"),
        ("epic games", "Entertainment"), ("epicgames", "Entertainment"),
        ("fortnite", "Entertainment"), ("free fire", "Entertainment"),
        ("pubg", "Entertainment"), ("bgmi", "Entertainment"),
        ("mobile legends", "Entertainment"), ("clash royale", "Entertainment"),
        ("clash of clans", "Entertainment"), ("genshin", "Entertainment"),

        // ── ENTERTAINMENT: Books / reading ───────────────────────────
        ("kindle", "Entertainment"), ("audible", "Entertainment"),
        ("scribd", "Entertainment"), ("magzter", "Entertainment"),
        ("storytel", "Entertainment"), ("pratilipi", "Entertainment"),
        ("kuku fm", "Entertainment"), ("kukufm", "Entertainment"),
        ("audiobook", "Entertainment"), ("ebook", "Entertainment"),

        // ── BILLS: Mobile carriers ───────────────────────────────────
        ("airtel", "Bills & Utilities"), ("jio", "Bills & Utilities"),
        ("vi ", "Bills & Utilities"), ("vodafone", "Bills & Utilities"),
        ("idea", "Bills & Utilities"), ("bsnl", "Bills & Utilities"),
        ("mtnl", "Bills & Utilities"),

        // ── BILLS: Broadband / DTH ───────────────────────────────────
        ("airtel xstream", "Bills & Utilities"),
        ("airtel fiber", "Bills & Utilities"),
        ("jio fiber", "Bills & Utilities"),
        ("jiofiber", "Bills & Utilities"),
        ("act fibernet", "Bills & Utilities"),
        ("hathway", "Bills & Utilities"), ("tata sky", "Bills & Utilities"),
        ("tatasky", "Bills & Utilities"), ("tata play", "Bills & Utilities"),
        ("dish tv", "Bills & Utilities"), ("dishtv", "Bills & Utilities"),
        ("d2h", "Bills & Utilities"), ("airtel digital", "Bills & Utilities"),
        ("sun direct", "Bills & Utilities"), ("siti cable", "Bills & Utilities"),
        ("you broadband", "Bills & Utilities"),
        ("broadband", "Bills & Utilities"), ("wifi", "Bills & Utilities"),
        ("internet", "Bills & Utilities"), ("recharge", "Bills & Utilities"),

        // ── BILLS: Electricity ───────────────────────────────────────
        ("electricity", "Bills & Utilities"), ("bescom", "Bills & Utilities"),
        ("mseb", "Bills & Utilities"), ("tata power", "Bills & Utilities"),
        ("adani electricity", "Bills & Utilities"),
        ("adani power", "Bills & Utilities"),
        ("torrent power", "Bills & Utilities"),
        ("kseb", "Bills & Utilities"), ("kpdcl", "Bills & Utilities"),
        ("tsspdcl", "Bills & Utilities"), ("pspcl", "Bills & Utilities"),
        ("uppcl", "Bills & Utilities"), ("bses", "Bills & Utilities"),
        ("ndmc", "Bills & Utilities"),

        // ── BILLS: Water ─────────────────────────────────────────────
        ("water bill", "Bills & Utilities"), ("bwssb", "Bills & Utilities"),
        ("hmwssb", "Bills & Utilities"), ("djb", "Bills & Utilities"),

        // ── BILLS: Gas ───────────────────────────────────────────────
        ("gas bill", "Bills & Utilities"), ("gas cylinder", "Bills & Utilities"),
        ("indane", "Bills & Utilities"), ("bharat gas", "Bills & Utilities"),
        ("bharatgas", "Bills & Utilities"), ("hp gas", "Bills & Utilities"),
        ("hpgas", "Bills & Utilities"),

        // ── SUBSCRIPTIONS: App stores / cloud ────────────────────────
        ("app store", "Subscriptions"), ("appstore", "Subscriptions"),
        ("google play", "Subscriptions"), ("playstore", "Subscriptions"),
        ("icloud", "Subscriptions"), ("apple one", "Subscriptions"),
        ("google one", "Subscriptions"), ("dropbox", "Subscriptions"),
        ("onedrive", "Subscriptions"), ("google drive", "Subscriptions"),

        // ── SUBSCRIPTIONS: Software ──────────────────────────────────
        ("zoom", "Subscriptions"), ("microsoft 365", "Subscriptions"),
        ("office 365", "Subscriptions"),
        ("google workspace", "Subscriptions"),
        ("slack", "Subscriptions"), ("notion", "Subscriptions"),
        ("figma", "Subscriptions"), ("adobe", "Subscriptions"),
        ("creative cloud", "Subscriptions"),
        ("github", "Subscriptions"), ("gitlab", "Subscriptions"),
        ("chatgpt", "Subscriptions"), ("openai", "Subscriptions"),
        ("claude", "Subscriptions"), ("anthropic", "Subscriptions"),
        ("perplexity", "Subscriptions"), ("canva", "Subscriptions"),
        ("grammarly", "Subscriptions"), ("1password", "Subscriptions"),
        ("nordvpn", "Subscriptions"), ("expressvpn", "Subscriptions"),
        ("vpn", "Subscriptions"),

        // ── RENT ─────────────────────────────────────────────────────
        ("rent", "Rent"), ("maintenance", "Rent"), ("society", "Rent"),
        ("nobroker", "Rent"), ("no broker", "Rent"),
        ("housing.com", "Rent"), ("magicbricks", "Rent"), ("99acres", "Rent"),
        ("nestaway", "Rent"), ("zolo", "Rent"), ("stanza living", "Rent"),
        ("colive", "Rent"), ("oyo life", "Rent"),

        // ── HEALTH: Pharmacies ───────────────────────────────────────
        ("apollo pharmacy", "Health"), ("1mg", "Health"),
        ("tata 1mg", "Health"), ("pharmeasy", "Health"),
        ("pharm easy", "Health"), ("netmeds", "Health"),
        ("medplus", "Health"), ("med plus", "Health"),
        ("wellness forever", "Health"), ("generic aadhaar", "Health"),
        ("frank ross", "Health"), ("guardian pharmacy", "Health"),

        // ── HEALTH: Hospitals ────────────────────────────────────────
        ("apollo hospital", "Health"), ("fortis", "Health"),
        ("manipal hospital", "Health"), ("max hospital", "Health"),
        ("narayana", "Health"), ("columbia asia", "Health"),
        ("medanta", "Health"), ("aiims", "Health"), ("kims", "Health"),
        ("rainbow hospital", "Health"),

        // ── HEALTH: Diagnostic / consultation ────────────────────────
        ("practo", "Health"), ("doctor", "Health"), ("dr.", "Health"),
        ("consultation", "Health"), ("lab test", "Health"),
        ("diagnostic", "Health"), ("diagnostics", "Health"),
        ("blood test", "Health"), ("x-ray", "Health"), ("xray", "Health"),
        ("mri", "Health"), ("ct scan", "Health"), ("ecg", "Health"),
        ("dental", "Health"), ("dentist", "Health"),
        ("orthopedic", "Health"), ("ortho", "Health"),
        ("dr lal pathlabs", "Health"), ("lal pathlabs", "Health"),
        ("metropolis", "Health"), ("thyrocare", "Health"),

        // ── HEALTH: Fitness ──────────────────────────────────────────
        ("cult.fit", "Health"), ("cure.fit", "Health"),
        ("cult fit", "Health"), ("cure fit", "Health"), ("cult", "Health"),
        ("curefit", "Health"), ("gym", "Health"), ("fitness", "Health"),
        ("gold's gym", "Health"), ("golds gym", "Health"),
        ("snap fitness", "Health"), ("anytime fitness", "Health"),
        ("fitternity", "Health"), ("zumba", "Health"), ("yoga", "Health"),
        ("crossfit", "Health"), ("pilates", "Health"),

        // ── HEALTH: Mental health / wellness ─────────────────────────
        ("betterhelp", "Health"), ("better help", "Health"),
        ("headspace", "Health"), ("wysa", "Health"),
        ("mindhouse", "Health"), ("therapy", "Health"),
        ("therapist", "Health"), ("counselling", "Health"),
        ("counseling", "Health"),

        // ── INVESTMENTS ──────────────────────────────────────────────
        ("zerodha", "Investments"), ("groww", "Investments"),
        ("upstox", "Investments"), ("kuvera", "Investments"),
        ("angel one", "Investments"), ("smallcase", "Investments"),
        // Rules match as substrings both ways, so no short ones ("sip" is in "gossip").
        ("paytm money", "Investments"), ("indmoney", "Investments"),
        ("mutual fund", "Investments"), ("gold bond", "Investments"),

        // ── INSURANCE ────────────────────────────────────────────────
        ("lic", "Insurance"), ("icici lombard", "Insurance"),
        ("hdfc ergo", "Insurance"), ("hdfc life", "Insurance"),
        ("star health", "Insurance"), ("max bupa", "Insurance"),
        ("niva bupa", "Insurance"), ("religare", "Insurance"),
        ("acko", "Insurance"), ("digit insurance", "Insurance"),
        ("policybazaar", "Insurance"), ("policy bazaar", "Insurance"),
        ("insurance", "Insurance"), ("mediclaim", "Insurance"),

        // ── HEALTH: Generic ──────────────────────────────────────────
        ("medicine", "Health"), ("tablets", "Health"),
        ("medical", "Health"), ("clinic", "Health"),
        ("hospital", "Health"), ("checkup", "Health"),
        ("check-up", "Health"), ("pharmacy", "Health"),

        // ── EDUCATION ────────────────────────────────────────────────
        ("byjus", "Education"), ("byju's", "Education"),
        ("unacademy", "Education"), ("vedantu", "Education"),
        ("upgrad", "Education"), ("simplilearn", "Education"),
        ("great learning", "Education"), ("scaler", "Education"),
        ("masai", "Education"), ("internshala", "Education"),
        ("coursera", "Education"), ("udemy", "Education"),
        ("edx", "Education"), ("khan academy", "Education"),
        ("khanacademy", "Education"), ("codecademy", "Education"),
        ("datacamp", "Education"), ("pluralsight", "Education"),
        ("linkedin learning", "Education"), ("skillshare", "Education"),
        ("masterclass", "Education"), ("duolingo", "Education"),
        ("babbel", "Education"), ("busuu", "Education"),
        ("school fees", "Education"), ("tuition", "Education"),
        ("coaching", "Education"), ("classes", "Education"),
        ("course", "Education"), ("kota", "Education"),
        ("allen institute", "Education"), ("aakash", "Education"),
        ("fiitjee", "Education"), ("resonance", "Education"),
        ("physicswallah", "Education"), ("physics wallah", "Education"),
        ("textbook", "Education"), ("textbooks", "Education"),
        ("stationery", "Education"),

        // ── TRAVEL ───────────────────────────────────────────────────
        ("makemytrip", "Travel"), ("make my trip", "Travel"),
        ("mmt", "Travel"), ("goibibo", "Travel"), ("ixigo", "Travel"),
        ("easemytrip", "Travel"), ("ease my trip", "Travel"),
        ("cleartrip", "Travel"), ("clear trip", "Travel"),
        ("yatra", "Travel"), ("thomas cook", "Travel"), ("sotc", "Travel"),
        ("cox & kings", "Travel"), ("cox and kings", "Travel"),
        ("kesari", "Travel"), ("oyo", "Travel"), ("airbnb", "Travel"),
        ("booking.com", "Travel"), ("agoda", "Travel"),
        ("expedia", "Travel"), ("trivago", "Travel"), ("treebo", "Travel"),
        ("fabhotels", "Travel"), ("fab hotels", "Travel"),
        ("zostel", "Travel"), ("hostelworld", "Travel"),
        ("trip.com", "Travel"), ("klook", "Travel"), ("viator", "Travel"),
        ("getyourguide", "Travel"), ("hotel", "Travel"),
        ("resort", "Travel"), ("homestay", "Travel"), ("villa", "Travel"),
        ("trip", "Travel"), ("vacation", "Travel"), ("holiday", "Travel"),
        ("tour", "Travel"), ("visa", "Travel"), ("passport", "Travel"),
        ("immigration", "Travel"),

        // ── PERSONAL CARE ────────────────────────────────────────────
        ("salon", "Personal Care"), ("parlor", "Personal Care"),
        ("parlour", "Personal Care"), ("haircut", "Personal Care"),
        ("hair cut", "Personal Care"), ("urbanclap", "Personal Care"),
        ("urban company", "Personal Care"), ("urban clap", "Personal Care"),
        ("naturals salon", "Personal Care"), ("jawed habib", "Personal Care"),
        ("lakme salon", "Personal Care"), ("looks salon", "Personal Care"),
        ("vlcc", "Personal Care"), ("habibs", "Personal Care"),
        ("toni & guy", "Personal Care"), ("toni and guy", "Personal Care"),
        ("spa", "Personal Care"), ("massage", "Personal Care"),
        ("ayurveda", "Personal Care"), ("manicure", "Personal Care"),
        ("pedicure", "Personal Care"), ("facial", "Personal Care"),
        ("waxing", "Personal Care"),

        // ── REPAYMENT ───────────────────────────────────────────────
        ("repayment", "Repayment"), ("payback", "Repayment"),
        ("paid back", "Repayment"), ("loan repay", "Repayment"),
        ("emi", "Repayment"), ("installment", "Repayment"),
        ("settled", "Repayment"), ("returned money", "Repayment"),

        // ── OTHER: Coworking ─────────────────────────────────────────
        ("wework", "Other"), ("awfis", "Other"), ("91springboard", "Other"),
        ("coworking", "Other"),

        // ── GIFTS & DONATIONS: Donations / religion ──────────────────
        ("donation", "Gifts & Donations"), ("donate", "Gifts & Donations"), ("charity", "Gifts & Donations"),
        ("temple", "Gifts & Donations"), ("mosque", "Gifts & Donations"), ("church", "Gifts & Donations"),
        ("gurudwara", "Gifts & Donations"), ("red cross", "Gifts & Donations"),
        ("give india", "Gifts & Donations"), ("giveindia", "Gifts & Donations"),
        ("akshay patra", "Gifts & Donations"),

        // ── GIFTS & DONATIONS: Gifts ─────────────────────────────────
        ("gift", "Gifts & Donations"), ("present", "Gifts & Donations"),
        ("fnp", "Gifts & Donations"), ("ferns n petals", "Gifts & Donations"),
        ("igp", "Gifts & Donations"), ("archies", "Gifts & Donations"),

        // ── OTHER: Pets ──────────────────────────────────────────────
        ("pet ", "Other"), ("vet ", "Other"), ("veterinary", "Other"),
        ("pet food", "Other"), ("pedigree", "Other"),
        ("royal canin", "Other"), ("whiskas", "Other"),
        ("heads up for tails", "Other"), ("supertails", "Other"),

        // ── OTHER: Alcohol ───────────────────────────────────────────
        ("beer", "Other"), ("wine", "Other"), ("vodka", "Other"),
        ("whisky", "Other"), ("whiskey", "Other"), ("rum", "Other"),
        ("scotch", "Other"), ("alcohol", "Other"), ("liquor", "Other"),
        ("kingfisher", "Other"), ("budweiser", "Other"),
        ("heineken", "Other"), ("corona", "Other"),
        ("blenders pride", "Other"), ("magic moments", "Other"),
        ("bira", "Other"), ("simba", "Other"), ("mcdowell", "Other"),
        ("imperial blue", "Other"),

        // ── OTHER: ATM / cash ────────────────────────────────────────
        ("atm", "Other"), ("atm withdrawal", "Other"),
        ("cash withdrawal", "Other"),
    ]
}
