// SPDX-License-Identifier: GPL-3.0-only
// MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
import Foundation

/// Playable character names per game, for sorting mods into character
/// folders. Names only (no art). Each entry is "Display Name" followed by
/// "|" and extra spellings mods use, comma separated; every spelling is
/// matched as whole words (CamelCase and digits split), so "HuTaoBody" and
/// "hu_tao" both match Hu Tao but "Amberlight" does not match Amber.
/// A missing character simply stays unsorted; add newer ones here.
enum ModCharacterCatalog {
    struct Entry: Sendable {
        let name: String
        /// Lowercased word sequences, longest first.
        let spellings: [[String]]
    }

    static func characters(forCoreName core: String) -> [Entry] {
        switch core {
        case "GIMI": return genshin
        case "SRMI": return starRail
        case "ZZMI": return zzz
        default: return []
        }
    }

    private static func parse(_ entries: [String]) -> [Entry] {
        entries.map { entry in
            let parts = entry.split(separator: "|", maxSplits: 1).map(String.init)
            let name = parts[0]
            var spellings = [words(name)]
            spellings.append([words(name).joined()])
            for extra in (parts.count > 1 ? parts[1] : "").split(separator: ",") {
                let spelled = words(String(extra))
                if !spelled.isEmpty { spellings.append(spelled) }
            }
            var unique: [[String]] = []
            for spelling in spellings where !unique.contains(spelling) { unique.append(spelling) }
            return Entry(name: name, spellings: unique.sorted { $0.count > $1.count })
        }
    }

    /// Lowercased words: split at anything not a letter or digit, at a
    /// lowercase-to-uppercase change, between letters and digits, and before
    /// the last capital of a run ("HTMLParser" → html, parser).
    static func words(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var previous: Character?
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            guard character.isLetter || character.isNumber else {
                if !current.isEmpty { result.append(current.lowercased()); current = "" }
                previous = nil
                continue
            }
            if let previous, !current.isEmpty {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                let split = (previous.isLowercase && character.isUppercase)
                    || (previous.isLetter && character.isNumber)
                    || (previous.isNumber && character.isLetter)
                    || (previous.isUppercase && character.isUppercase && (next?.isLowercase ?? false))
                if split { result.append(current.lowercased()); current = "" }
            }
            current.append(character)
            previous = character
        }
        if !current.isEmpty { result.append(current.lowercased()) }
        return result
    }

    static let genshin = parse([
        "Aino", "Albedo", "Alhaitham|alhaitam", "Aloy", "Alyosha", "Amber", "Anastasya|tsaritsa",
        "Arataki Itto|itto", "Arlecchino|arle", "Baizhu", "Barbara", "Beidou", "Bennett|benny", "Candace",
        "Charlotte", "Chasca", "Chevreuse", "Chiori", "Chongyun", "Citlali", "Clorinde", "Collei",
        "Columbina", "Cyno", "Dahlia", "Danica", "Dehya", "Diluc", "Diona", "Dori", "Durin", "Emilie",
        "Escoffier", "Eula", "Faruzan", "Fischl", "Flins", "Freminet", "Furina|focalors", "Gaming", "Ganyu",
        "Gorou", "Hu Tao", "Iansan", "Ifa", "Illuga", "Ineffa", "Jahoda", "Jean", "Kachina",
        "Kaedehara Kazuha|kazuha", "Kaeya", "Kamisato Ayaka|ayaka", "Kamisato Ayato|ayato", "Kaveh", "Keqing",
        "Kinich", "Kirara", "Klee", "Kujou Sara|sara", "Kuki Shinobu|shinobu", "Lan Yan", "Lauma", "Layla",
        "Linnea", "Lisa", "Lohen", "Lynette", "Lyney", "Manekin|manekina", "Mavuika", "Mika", "Mitya", "Mona",
        "Mualani", "Nahida", "Navia", "Nefer", "Neuvillette", "Nicole", "Nilou", "Ningguang", "Noelle",
        "Odette", "Ororon", "Prune", "Qiqi", "Raiden Shogun|raiden, raiden shougun, shougun", "Razor",
        "Rosaria", "Sandrone", "Sangonomiya Kokomi|kokomi", "Sayu", "Sethos", "Shenhe",
        "Shikanoin Heizou|heizou", "Sigewinne", "Skirk", "Sucrose", "Tartaglia|childe", "Thoma", "Tighnari",
        "Traveler|traveller, aether, lumine, player boy, player girl", "Valeriy", "Varesa", "Varka", "Venti",
        "Vesna", "Vodyanitsa", "Wanderer|scaramouche, scara, kunikuzushi", "Wriothesley", "Xiangling",
        "Xianyun|cloud retainer", "Xiao", "Xilonen", "Xingqiu", "Xinyan", "Yae Miko|yae", "Yanfei", "Yaoyao|yao yao",
        "Yelan", "Yoimiya", "Yumemizuki Mizuki|mizuki", "Yun Jin", "Zhongli", "Zibai",
    ])

    static let starRail = parse([
        "Acheron", "Aglaea", "Anaxa", "Archer", "Argenti", "Arlan", "Asta", "Aventurine", "Bailu",
        "Black Swan", "Blade", "Boothill", "Bronya", "Castorice", "Cerydra", "Cipher", "Clara", "Cyrene",
        "Dan Heng Imbibitor Lunae|imbibitor lunae, dhil", "Dan Heng", "Dr. Ratio", "Evernight",
        "Feixiao", "Firefly", "Fu Xuan", "Fugue", "Gallagher", "Gepard", "Guinaifen", "Hanya", "Herta",
        "Himeko", "Hook", "Huohuo", "Hyacine", "Hysilens", "Jade", "Jiaoqiu", "Jing Yuan", "Jingliu", "Kafka",
        "Lingsha", "Luka", "Luocha", "Lynx", "March 7th|march 7, march seventh", "Misha", "Moze",
        "Mydei|mydeimos", "Natasha", "Pela", "Phainon", "Qingque", "Rappa", "Robin", "Ruan Mei", "Saber",
        "Sampo", "Seele", "Serval", "Silver Wolf", "Sparkle", "Sunday", "Sushang", "The Herta|madam herta",
        "Tingyun", "Topaz", "Trailblazer|caelus, stelle, player boy, player girl", "Tribbie", "Welt", "Xueyi",
        "Yanqing", "Yukong", "Yunli",
    ])

    static let zzz = parse([
        "Alice", "Anby|anby demara", "Anton", "Astra Yao|astra", "Banyue", "Belle", "Ben|ben bigger",
        "Billy|billy kid", "Burnice", "Caesar", "Corin", "Ellen|ellen joe", "Evelyn", "Grace|grace howard",
        "Harumasa|asaba harumasa", "Hugo", "Jane Doe|jane", "Ju Fufu", "Koleda", "Lighter", "Lucia", "Lucy",
        "Lycaon|von lycaon", "Manato", "Miyabi|hoshimi miyabi", "Nekomata|nekomiya mana", "Nicole|nicole demara",
        "Orphie", "Pan Yinhu", "Piper", "Pulchra", "Qingyi", "Rina|alexandrina", "Seed", "Seth",
        "Soldier 0 Anby|s0 anby", "Soldier 11", "Soukaku", "Trigger", "Vivian", "Wise", "Yanagi|tsukishiro yanagi",
        "Yidhari", "Yixuan", "Yuzuha|ukinami yuzuha", "Zhao", "Zhu Yuan",
    ])
}

/// Finds the character a mod is for from its names and INI text.
struct ModCharacterMatcher {
    let characters: [ModCharacterCatalog.Entry]
    /// Longest spellings first across all characters, so "The Herta" wins
    /// over "Herta" and "Soldier 0 Anby" over "Anby".
    private let spellings: [(words: [String], character: Int)]

    init(characters: [ModCharacterCatalog.Entry]) {
        self.characters = characters
        var all: [(words: [String], character: Int)] = []
        for (index, character) in characters.enumerated() {
            for spelling in character.spellings { all.append((spelling, index)) }
        }
        spellings = all.sorted { $0.words.count > $1.words.count }
    }

    /// Names that are also ordinary words in INI section names ("KeyTrigger",
    /// "ShaderHook"): only a mod's own names count for them.
    static let commonWords: Set<String> = ["amber", "archer", "ben", "gaming", "grace", "hook", "jade", "lighter",
        "razor", "robin", "saber", "seed", "sunday", "trigger", "wise", "ifa", "aino", "lucia", "alice"]

    /// The characters named in `text`, once per mention.
    func mentions(in text: String) -> [Int] {
        let words = ModCharacterCatalog.words(text)
        var found: [Int] = []
        var index = 0
        while index < words.count {
            var matched = false
            for spelling in spellings where spelling.words.count <= words.count - index {
                if Array(words[index..<(index + spelling.words.count)]) == spelling.words {
                    found.append(spelling.character)
                    index += spelling.words.count
                    matched = true
                    break
                }
            }
            if !matched { index += 1 }
        }
        return found
    }

    struct Evidence {
        var names: [String] = []
        var origin: String?
        var iniFiles: [String] = []
        var sections: [String] = []
        var namespaces: [String] = []
        /// Lowercased `hash =` values of its texture overrides.
        var hashes: [String] = []
    }

    /// The character with clearly the most evidence, and where it came from.
    func best(_ evidence: Evidence) -> (character: Int, reason: ModSortSuggestion.Reason)? {
        var scores: [Int: Int] = [:]
        var reasons: [Int: ModSortSuggestion.Reason] = [:]
        func add(_ text: String, weight: Int, reason: ModSortSuggestion.Reason, cap: Int = .max) {
            var counted: [Int: Int] = [:]
            for character in mentions(in: text) where counted[character, default: 0] < cap {
                counted[character, default: 0] += 1
                scores[character, default: 0] += weight
                if reasons[character] == nil { reasons[character] = reason }
            }
        }
        for name in evidence.names { add(name, weight: 6, reason: .name, cap: 1) }
        if let origin = evidence.origin { add(origin, weight: 5, reason: .archive, cap: 1) }
        for file in evidence.iniFiles { add(file, weight: 3, reason: .iniFile, cap: 1) }
        for namespace in evidence.namespaces { add(namespace, weight: 3, reason: .iniSections, cap: 1) }
        // Sections count once each, up to 10 per character, so one long INI
        // can't outweigh the mod's own name.
        var sectionScores: [Int: Int] = [:]
        for section in evidence.sections {
            for character in Set(mentions(in: section)) where sectionScores[character, default: 0] < 10
                && !Self.commonWords.contains(characters[character].name.lowercased()) {
                sectionScores[character, default: 0] += 1
                scores[character, default: 0] += 1
                if reasons[character] == nil { reasons[character] = .iniSections }
            }
        }
        let ranked = scores.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let top = ranked.first, top.value >= 3 else { return nil }
        if ranked.count > 1, ranked[1].value * 2 > top.value { return nil }
        return (top.key, reasons[top.key] ?? .iniSections)
    }
}

/// A proposed move of one unsorted mod into a character's folder.
public struct ModSortSuggestion: Sendable, Equatable, Identifiable {
    public enum Reason: String, Sendable {
        /// The mod's name or folder names the character.
        case name
        /// The archive or folder it was imported from does.
        case archive
        /// An INI file's name does.
        case iniFile
        /// Its INI sections or namespace do.
        case iniSections
        /// A rule in `_Sorting Rules.md` says so.
        case userRule
        /// Its texture overrides use the character's hashes, known from
        /// the user's folders or an added fix file.
        case hashes
    }

    public var id: String { modID }
    public let modID: String
    public let modName: String
    /// The mod folder to move it into: an existing one when one matches.
    public let folder: String
    public let reason: Reason
    /// True when `folder` doesn't exist yet and would be created.
    public let createsFolder: Bool
}
