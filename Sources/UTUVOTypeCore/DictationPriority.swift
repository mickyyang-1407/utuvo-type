import Foundation

/// Reorder known vocabulary before the recognizer's word/character cap. Never
/// turn free-form field text, an app name or a window title into a new hint.
public enum DictationPriority {
    public static func terms(dictionary: DictionarySync, packs: [String], before: String = "",
                             after: String = "", labels: [String] = [],
                             now: Double = Date().timeIntervalSince1970) -> [String] {
        let recent = dictionary.entries.values.filter {
            $0.source == .auto && $0.output != nil && (0...604_800).contains(now - $0.at)
        }.sorted { $0.at == $1.at ? ($0.output ?? "") < ($1.output ?? "") : $0.at > $1.at }
        var seen = Set<String>()
        var result: [String] = []
        for entry in recent {
            guard let term = entry.output, !term.isEmpty, seen.insert(term).inserted else { continue }
            result.append(term)
            if result.count == 3 { break }
        }
        let fields = [String(before.suffix(500)), String(after.prefix(200))] + labels.map { String($0.prefix(120)) }
        guard fields.contains(where: { !$0.isEmpty }) else { return result }
        let folded = fields.map { $0.lowercased() as NSString }
        let personal = dictionary.live.map { $0.value.isEmpty ? $0.key : $0.value }
        let candidates = personal + BuiltInVocabulary.productNames + packs.filter { !BuiltInVocabulary.asrHintExclusions.contains($0) }
        var matches: [(term: String, distance: Int)] = []
        for term in candidates where (2...40).contains(term.count) && seen.insert(term).inserted {
            let word = term.lowercased()
            let distance = folded.enumerated().compactMap { i, field -> Int? in
                guard field.length > 0 else { return nil }
                let range = field.range(of: word, options: i == 0 ? [.literal, .backwards] : .literal)
                guard range.location != NSNotFound else { return nil }
                let end = NSMaxRange(range)
                // Do not promote AI for "mail", or Pro for "Project".
                if asciiWord(field.character(at: range.location)), range.location > 0,
                   asciiWord(field.character(at: range.location - 1)) { return nil }
                if asciiWord(field.character(at: end - 1)), end < field.length,
                   asciiWord(field.character(at: end)) { return nil }
                if i == 0 { return field.length - end }
                return i == 1 ? range.location : 1000 + i
            }.min()
            if let distance { matches.append((term, distance)) }
        }
        let sorted = matches.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.term.count != $1.term.count { return $0.term.count > $1.term.count }
            return $0.term < $1.term
        }
        return result + sorted.prefix(6).map(\.term)
    }

    private static func asciiWord(_ unit: unichar) -> Bool {
        (97...122).contains(unit) || (48...57).contains(unit) || unit == 95
    }
}
