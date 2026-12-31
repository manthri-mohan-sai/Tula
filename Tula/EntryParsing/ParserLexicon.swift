import Foundation

/// Every word list the entry parser uses, as data. Codable, so iOS and Android can load the same JSON.
/// In number lists the position gives the value, and "/" separates different words for the same number.
/// Hindi, Telugu and Tamil spellings are matched loosely ("chalis" also finds "chaalees"), so one spelling is enough.
struct ParserLexicon: Codable {

    // MARK: Numbers

    /// 0...9
    var englishUnits = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    /// 10...19
    var englishTeens = ["ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    /// 20, 30 ... 90
    var englishTens = ["twenty", "thirty", "forty/fourty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    /// 1...99: Hindi has a separate word for every one.
    var hindi = [
        "ek", "do", "teen", "char", "paanch", "chhe/chhah", "saat", "aath", "nau", "das/dus", "gyarah", "barah", "terah", "chaudah", "pandrah",
        "solah", "satrah", "atharah", "unnis", "bees", "ikkis", "bais", "teis/teyis", "chaubis", "pachis/pachchis", "chhabbis", "sattais", "atthais/athais",
        "untis/unatis", "tees", "ikattis/iktis", "battis", "taintis/tetis", "chautis/chauntis", "paintis", "chhattis", "saintis", "adtis/artis",
        "untalis", "chalis", "iktalis", "bayalis", "taintalis/tetalis", "chauvalis/chawalis", "paintalis", "chhiyalis", "saintalis", "adtalis",
        "unchas", "pachas", "ikyavan/ikyawan", "bavan/bawan", "tirpan", "chauvan/chauwan", "pachpan", "chhappan", "sattavan/sattawan",
        "atthavan/atthawan", "unsath", "saath", "iksath", "basath", "tirsath", "chausath", "painsath", "chhiyasath", "sadsath/sarsath",
        "adsath/arsath", "unhattar", "sattar", "ikhattar", "bahattar", "tihattar", "chauhattar", "pachhattar/pichattar", "chhihattar", "satattar",
        "athattar", "unasi/unyasi", "assi", "ikyasi", "bayasi", "tirasi", "chaurasi", "pachasi", "chhiyasi", "sattasi", "atthasi", "navasi", "nabbe",
        "ikyanve", "baanve", "tiranve", "chauranve", "pachanve/pachyanve", "chhiyanve", "sattanve", "atthanve", "ninyanve/ninyanbe"]
    /// 1...10, then 20, 30 ... 90
    var teluguUnits = ["okati/okka", "rendu", "moodu", "nalugu", "aidu", "aaru", "edu", "enimidi", "tommidi", "padi"]
    var teluguTens = ["iravai", "muppai", "nalabhai/nalabai", "yabhai/yabai", "aravai", "debbai/debbhai", "enabhai/enabai", "tombhai/tombai"]
    var tamilUnits = ["onnu", "rendu", "moonu", "naalu", "anju", "aaru", "ezhu", "ettu", "ombadhu", "pathu"]
    var tamilTens = ["irubadhu/irupathu", "muppadhu/muppathu", "narpadhu/naapadhu", "ambadhu/aimbadhu", "arubadhu", "ezhubadhu", "enbadhu", "thonnooru"]
    /// 200, 300 ... 900 in one word
    var tamilHundreds = ["irunooru", "munnooru", "naanooru", "ainooru", "arunooru", "ezhunooru", "ennooru"]
    var scales: [String: Double] = [
        "hundred": 100, "hundreds": 100, "sau": 100, "sow": 100, "vanda": 100, "vandala": 100, "vandalu": 100, "nooru": 100,
        "thousand": 1000, "thousands": 1000, "hazar": 1000, "hajar": 1000, "veyyi": 1000, "velu": 1000, "vela": 1000, "aayiram": 1000,
        "lakh": 100_000, "lakhs": 100_000, "lac": 100_000, "lacs": 100_000, "million": 1_000_000,
        "crore": 10_000_000, "crores": 10_000_000, "karod": 10_000_000]
    /// Glued to or following a figure: "5k", "2 cr". Capital "L" is handled apart: litres or lakh.
    var scaleLetters: [String: Double] = ["k": 1000, "cr": 10_000_000]
    /// Value of the word itself before a scale: "dedh sau" = 150.
    var fractionNumbers: [String: Double] = ["dedh": 1.5, "derh": 1.5, "dhai": 2.5, "adhai": 2.5]
    /// Shift applied to the next number: "saade teen sau" = 350, "sava sau" = 125.
    var fractionShifts: [String: Double] = ["sadhe": 0.5, "sade": 0.5, "sava": 0.25, "sawa": 0.25, "savva": 0.25, "paune": -0.25, "pauna": -0.25]
    /// Ordinary words as well as numbers ("do", "teen", "saath" = with). They count only beside a scale or currency word.
    var weakNumbers: Set<String> = ["ek", "do", "teen", "char", "chhe", "nau", "das", "dus", "bees", "tees", "saat", "saath", "sow", "edu", "anju", "sade", "okka", "vela", "padi", "barah", "terah"]
    var halves: Set<String> = ["half", "aadha", "aadhi"]
    /// 1st...20th, as words
    var ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth",
                    "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]

    // MARK: Money

    var currency: Set<String> = ["₹", "rs", "inr", "rupee", "rupees", "rupaye", "rupaya", "rupaiya", "rupaiye", "rupay", "rupya", "rupiya", "rupayalu", "rubai", "bucks"]
    /// The ones that may also stand before the figure. "Rupay 500" is a card, so it is not here.
    var leadingCurrency: Set<String> = ["₹", "rs", "inr", "rupees"]
    var paise: Set<String> = ["paise", "paisa"]

    // MARK: Counts and measures

    /// "6x bread": six of what follows.
    var timesSign = "x"

    /// Every unit with its canonical singular. `EntryDraft.measures` lists the ones that are not goods.
    var units: [String: String] = [
        "kg": "kg", "kgs": "kg", "kilo": "kg", "kilos": "kg", "g": "g", "gm": "g", "gms": "g", "gram": "g", "grams": "g",
        "mg": "mg", "l": "l", "ltr": "l", "litre": "l", "litres": "l", "liter": "l", "liters": "l", "ml": "ml",
        "dozen": "dozen", "dozens": "dozen", "packet": "packet", "packets": "packet", "pack": "packet", "packs": "packet",
        "plate": "plate", "plates": "plate", "cup": "cup", "cups": "cup", "bottle": "bottle", "bottles": "bottle",
        "piece": "piece", "pieces": "piece", "pcs": "piece", "pc": "piece", "item": "item", "items": "item", "box": "box", "boxes": "box", "bunch": "bunch", "bunches": "bunch",
        "ream": "ream", "reams": "ream", "strip": "strip", "strips": "strip",
        "day": "day", "days": "day", "din": "day", "week": "week", "weeks": "week", "hafte": "week", "month": "month", "months": "month", "mahine": "month", "year": "year", "years": "year",
        "night": "night", "nights": "night", "hour": "hour", "hours": "hour", "ghante": "hour", "minute": "minute", "minutes": "minute", "mins": "minute",
        "people": "people", "persons": "people", "person": "people", "pax": "people", "guests": "people", "friends": "people", "adults": "people", "colleagues": "people", "members": "people", "km": "km", "kms": "km", "gb": "gb", "mb": "mb",
        "watt": "watt", "watts": "watt", "inch": "inch", "inches": "inch", "metre": "metre", "metres": "metre", "meter": "metre", "meters": "metre", "ways": "way", "sqft": "sqft"]
    var perWords: Set<String> = ["per", "a", "/"]
    var eachWords: Set<String> = ["each", "apiece"]
    var totalWords: Set<String> = ["total", "altogether"]
    /// Charges that belong to the bill before them, never an expense of their own.
    var billCharges: Set<String> = ["tip", "gst", "tax", "delivery", "packing", "service", "charge", "charges", "fee"]
    var reductions: Set<String> = ["off", "discount", "cashback", "minus", "coupon", "less"]
    /// "toll 85 twice"
    var repeats: [String: Double] = ["twice": 2, "thrice": 3]
    /// The rest of `reductions` leave the stated price as what was paid.
    var netReductions: Set<String> = ["off", "minus", "less"]
    /// "were 4000 but got them for 2600"
    var formerPriceWords: Set<String> = ["were", "was", "mrp", "originally", "original", "marked", "priced"]
    /// A figure right after one of these names something; it is never a price.
    var referenceWords: Set<String> = ["number", "otp", "ref", "invoice", "id", "txn", "code", "seat", "flat", "sector", "platform", "pin", "gst"]

    /// The same, but these are also things people pay for: "table 900".
    var pricedReferences: Set<String> = ["token", "table", "room"]
    var routeWords: Set<String> = ["bus", "train", "route"]
    var fareWords: Set<String> = ["ticket", "pass", "fare", "bus"]

    // MARK: Dates

    var months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    /// Sunday first.
    var weekdays = ["sunday/ravivar/itvaar/itwar", "monday/somvar/somwar", "tuesday/mangalvar/mangalwar", "wednesday/budhvar/budhwar",
                    "thursday/guruvar/guruwar", "friday/shukravar/shukrawar", "saturday/shanivar/shaniwar"]
    /// "Sunday market" is a place, not a date.
    var weekdayCompounds: Set<String> = ["market", "bazaar", "bazar", "santha", "mandi", "special", "brunch", "sale"]
    /// Days before today.
    var dayWords: [String: Int] = ["today": 0, "tonight": 0, "aaj": 0, "yesterday": 1, "kal": 1, "ninna": 1, "parso": 2, "monna": 2, "tomorrow": -1]
    var agoWords: Set<String> = ["ago", "back", "pehle"]
    /// Fixed holidays as month and day, read only after "on" or "last" ("christmas gift" is an item).
    var holidays: [String: [Int]] = ["christmas": [12, 25], "xmas": [12, 25]]
    /// Said dates that name no single day. The entry asks which.
    var vagueDates: [String] = ["last month", "this month", "last year", "last weekend", "this weekend", "the weekend", "few days ago", "a few days ago", "couple of days ago",
                                "a couple of days ago", "some days ago", "few days back", "a few days back", "some days back", "the other day", "pichle hafte", "pichle mahine"]
    /// Read only after "on", "last" or "during" ("diwali sweets" is an item).
    var movableFestivals: Set<String> = ["diwali", "deepavali", "holi", "eid", "ugadi", "dasara", "dussehra", "pongal", "sankranti", "onam", "navratri", "rakhi", "ganesh"]
    /// Hour used when only a part of the day is said.
    var dayparts: [String: Int] = ["morning": 9, "subah": 9, "noon": 12, "afternoon": 14, "dopahar": 14, "evening": 19, "shaam": 19, "sham": 19, "night": 21, "raat": 21]
    /// Need no "this" or "yesterday" beside them.
    var freeDayparts: Set<String> = ["subah", "dopahar", "shaam", "sham", "raat"]

    // MARK: Roles

    var strongSeparators: Set<String> = ["then", "also", "plus", "phir"]
    var softSeparators: Set<String> = ["and", "aur", "mariyu"]
    var places: Set<String> = ["at", "from"]
    var payWith: Set<String> = ["using", "via", "by", "through", "with", "from", "on", "in", "paid"]
    /// Postpositions: the noun comes before them ("Apollo se", "Swiggy pe").
    var postpositions: Set<String> = ["se", "pe", "par", "ko", "mein", "lo", "nunchi", "nundi", "daggara", "deggara", "la", "kitta", "lerndhu", "lendhu"]
    /// These also follow things and times ("doodh pe 50"), so they name a shop only after a word that looks like a name.
    var loosePostpositions: Set<String> = ["pe", "par", "mein"]
    /// "SBI tho", "Mayur card tho": what it was paid with, or who with.
    var instrumentWords: Set<String> = ["tho", "thoti", "oda", "udan"]
    /// "Raju ki 500 ichanu": who got it, when the verb says something was given. Otherwise what it was for.
    var dativeWords: Set<String> = ["ki", "ku", "kosam", "kaga"]
    var givingVerbs: Set<String> = ["ichanu", "ichaanu", "ichha", "icchanu", "pampanu", "pampinchanu", "kuduthen", "koduthen", "anupinen"]
    /// The same words joined to a name: "clublo", "Swiggy-lo", "kadaila".
    var joinedEndings: [String] = ["nunchi", "lerndhu", "tho", "lo", "la", "ki", "ku"]
    /// A kind of place, not its name: "club lo lunch".
    var plainPlaces: Set<String> = ["club", "shop", "market", "office", "bazaar", "bazar", "mandi", "dukan", "dukaan", "ghar", "kadai", "angadi", "kottu", "illu", "veedu",
                                    "mall", "station", "airport", "college", "school"]
    /// "auto wale ko", "auto vadiki": whoever does it.
    var vendorWords: Set<String> = ["wala", "wale", "wali", "walla", "vadu", "vadi", "kaaran"]
    var fillers: Set<String> = [
        "i", "we", "my", "the", "a", "an", "of", "some", "is", "was", "it", "for", "worth", "to", "in", "me", "mein", "order", "ordered",
        "spent", "spend", "spending", "bought", "buy", "paid", "pay", "got", "had", "ate", "drank", "took", "gave", "sent", "purchased", "transferred",
        "ka", "ki", "ke", "liye", "diya", "diye", "di", "kiya", "kiye", "kharch", "kharcha", "lage", "laga", "gaye", "hua", "maine", "liya",
        "around", "about", "approx", "approximately", "amount", "cost", "costs", "total", "please", "no", "ending", "altogether", "only", "just",
        "so", "all", "went", "go", "filled", "called", "picked", "up", "will",
        "dala", "dali", "dalwaya", "khaya", "khayi", "piya", "khareeda", "kharida", "bhara", "bharwaya", "hum", "humne", "mujhe",       // Hindi
        "nenu", "naku", "konnanu", "konna", "kattanu", "pettanu", "taganu", "tinnanu", "ayyindi", "ayindi", "ayyayi",                       // Telugu
        "naan", "enaku", "enakku", "vanginen", "vaanginen", "kattinen", "saptten", "saapten", "kudichen", "poten", "aachu", "selavu"]       // Tamil
    /// What someone did at the shop. After its name, one of these ends the name and starts the thing bought.
    var buyingVerbs: Set<String> = ["buying", "purchasing", "getting", "having", "ordering", "eating", "drinking", "taking",
                                    "bought", "purchased", "got", "had", "ordered", "ate", "drank", "took"]
    /// Before a priced thing, these say it is inside the amount already given.
    var partWords: Set<String> = ["with", "including", "includes", "include", "incl"]
    /// "Of the last amount": what follows is inside it. One list for all four languages, which put it in the same place.
    var partPhrases: [[String]] = [
        "out of which", "out of that", "out of it", "of which", "of that", "of it", "of them", "of those", "in which", "in that", "among them",      // English
        "jisme se", "jismein se", "jis me se", "jis mein se", "jisme", "jismein", "jis me", "jis mein",                                  // Hindi
        "usme se", "usmein se", "us me se", "us mein se", "usme", "usmein", "us me", "us mein", "isme se", "ismein se", "isme", "ismein",
        "andulo", "andhulo", "indulo", "indhulo", "vaatilo", "vatilo",                                                                   // Telugu
        "adhula", "athula", "adula", "idhula", "adhil", "athil",                                                                         // Tamil
    ].map { $0.split(separator: " ").map(String.init) }.sorted { $0.count > $1.count }
    var payVerbs: Set<String> = ["paid", "pay", "gave", "sent", "transferred", "give", "send"]
    var people: Set<String> = ["mom", "dad", "mother", "father", "amma", "nanna", "wife", "husband", "brother", "sister",
                               "son", "daughter", "friend", "friends", "family", "me", "kids", "colleagues", "team"]

    // MARK: Corrections

    /// Start a correction on their own: "sorry 450", "actually 450".
    var correctionCues: Set<String> = ["sorry", "actually", "wait", "rather", "nahi", "nahin", "oops", "correction"]
    /// Start one only when doubled or followed by a figure that directly follows another: "no no 220", "30 no 40".
    var weakCorrectionCues: Set<String> = ["no", "mean", "meant", "make"]
    /// May stand between the cue and the new figure.
    var correctionFillers: Set<String> = ["i", "it", "it's", "its", "is", "was", "that", "not"]
    var undoWords: Set<String> = ["scratch", "cancel", "delete", "undo"]

    // MARK: Names

    /// Shops whose name holds a number. The person's own shops join these once saved, so this only covers the first visit.
    /// Digits and number words match each other: "7 eleven", "7-Eleven" and "seven eleven" are one shop.
    var numberedShops: [String] = ["7 eleven", "24 seven", "24 7", "24/7", "99 pancakes", "1 mg", "tata 1 mg", "4700 bc", "box 8", "forever 21", "5 star chicken",
                                   "1441 pizzeria", "one 8 commune", "24 letter mantra"]
    /// A name with one of these in it is a shop even when nothing says "at": "Parson's Cafe".
    var shopNouns: Set<String> = ["cafe", "restaurant", "hotel", "store", "stores", "mart", "supermarket", "bakery", "bakers", "sweets", "salon", "saloon", "pharmacy",
                                  "medicals", "clinic", "hospital", "dhaba", "bhavan", "bhawan", "bar", "pub", "pizzeria", "studio", "canteen", "mess", "kirana", "textiles",
                                  "jewellers", "opticals", "electronics", "hardware", "traders", "enterprises", "tiffins", "darshini", "commune", "brothers", "sons"]
    /// "flowers for pooja": what it was for, not another thing bought.
    var purposes: Set<String> = ["pooja", "puja", "birthday", "party", "wedding", "function", "anniversary", "festival", "home", "house", "office", "school", "college", "trip", "guests", "neighbours", "neighbors"]

    /// Products whose model number is part of the name.
    var modelPrefixes: Set<String> = ["iphone", "galaxy", "pixel", "redmi", "realme", "oneplus", "nord", "ps", "windows", "note", "bullet", "class", "size"]
    /// Names holding a digit, a number word or a joining "and": one word to the parser.
    var fixedNames: [String] = [
        "5 star", "five star", "7 up", "3 roses", "50 50", "one plus", "park plus",
        "fish and chips", "mac and cheese", "salt and pepper",
        "marks and spencer", "bed bath and beyond", "bath and body works", "h and m", "m and m", "peanut butter and jelly"]
    /// "chicken 65" alone may well be 65 rupees, so these are names only when another figure is present.
    var fixedNamesBesidePrice: [String] = ["chicken 65", "gobi 65", "paneer 65", "mushroom 65"]
    /// Dishes and products made of words that are also groceries on their own.
    var compounds: [String] = [
        "ginger garlic paste", "curd rice", "lemon rice", "egg rice", "coconut rice", "chicken rice", "butter chicken", "butter naan", "butter roti",
        "garlic naan", "chicken biryani", "mutton biryani", "egg biryani", "paneer butter masala", "chicken curry", "egg curry", "fish curry", "dal rice",
        "bread butter", "bread omelette", "milk chocolate", "coconut milk", "coconut water", "mango juice", "orange juice", "lemon tea", "ginger tea",
        "onion dosa", "butter dosa", "masala dosa", "onion rings", "potato chips", "tomato sauce", "tomato soup", "chicken soup", "rice flour"]
    /// Brands that are also ordinary words: merchants only after "at" or "from".
    var ambiguousBrands: Set<String> = ["social", "lifestyle", "landmark", "shell", "vi", "notion", "voot", "district", "claude", "meru", "indigo", "crossword",
                                        "home", "lic", "plum", "spectra"]
    /// Banks and wallets, so that one the person has not added is asked about instead of becoming an item.
    var bankNames: Set<String> = ["hdfc", "icici", "sbi", "axis", "kotak", "idfc", "indusind", "canara", "pnb", "federal", "rbl", "citi", "hsbc", "amex", "baroda", "paytm", "slice", "onecard"]

    /// Cards nobody pays with: "sim card 200" is what was bought.
    var otherCards: Set<String> = ["sim", "greeting", "birthday", "gift", "pan", "aadhaar", "aadhar", "id", "ration", "visiting", "business", "wedding",
                                   "invitation", "memory", "sd", "report", "voter", "health", "score", "post", "this", "that", "one"]
    /// Also the name of an app people pay with, or an ordinary word: an account only after "using" or "via".
    var weakBankNames: Set<String> = ["paytm", "slice", "federal"]

    // MARK: Bills

    /// Things a shop sells. A cab ride and a coffee never share a bill; soap and rice may.
    var goodsCategories: Set<String> = ["groceries", "food", "personal care", "health", "shopping"]

    /// Eaten at different times, so never on one bill: "breakfast 80 lunch 150".
    var meals: Set<String> = ["breakfast", "brunch", "lunch", "dinner", "supper", "nashta"]

    static let standard = ParserLexicon()
}
