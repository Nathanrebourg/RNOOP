import XCTest

/// French as the app ships it: the words some figures rely on, and two rules every entry keeps.
final class FrenchCatalogueTests: XCTestCase {
    /// Key to French, variations by plural included.
    private static let entries: [(key: String, french: String)] = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Strand/Resources/Localizable.xcstrings")
        guard let data = try? Data(contentsOf: url),
              let strings = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any] else { return [] }
        func values(_ entry: [String: Any]) -> [String] {
            let own = (entry["stringUnit"] as? [String: Any])?["value"] as? String
            let varied = (entry["variations"] as? [String: [String: [String: Any]]])?.values.flatMap { $0.values.flatMap(values) } ?? []
            return [own].compactMap { $0 } + varied
        }
        return strings.flatMap { key, value -> [(key: String, french: String)] in
            let localizations = (value as? [String: Any])?["localizations"] as? [String: [String: Any]]
            return localizations?["fr"].map { values($0).map { (key, $0) } } ?? []
        }
    }()

    private func french(_ key: String) -> String? { Self.entries.first { $0.key == key }?.french }

    /// "20 ans", "15,2 /min", "8 500 pas".
    func testWordsThatCompleteAFigure() {
        XCTAssertEqual(["yrs", "rpm", "steps"].map(french), ["ans", "/min", "pas"])
        XCTAssertEqual(french("breaths/min"), french("rpm"), "one unit for the respiratory rate, whichever page shows it")
        XCTAssertEqual(french("Home"), "Accueil")
        XCTAssertEqual(french("Strength"), "Musculation")
    }

    /// The app addresses its user as "vous".
    func testEveryEntryIsFormal() throws {
        XCTAssertGreaterThan(Self.entries.count, 5_000)
        let informal = try NSRegularExpression(pattern: #"(?<![\w’'])(tu|toi|te|ton|ta|tes|tiens?|tiennes)(?![\w’'])|^(Pose|Appuie|Choisis|Touche|Glisse|Maintiens|Règle|Connecte|Essaie|Regarde|Porte|Mets|Fais|Attends) "#,
                                               options: [.caseInsensitive])
        for (key, text) in Self.entries where informal.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            XCTFail("\(key) => \(text)")
        }
    }

    /// A placeholder of another type, or one too many, prints a wrong figure or crashes.
    func testPlaceholdersAreThoseOfTheKey() throws {
        let placeholder = try NSRegularExpression(pattern: #"%(?:(\d+)\$)?(lld|llu|lf|@|d|f)"#)
        func kinds(_ text: String) -> [Int: String] {
            let plain = text.replacingOccurrences(of: "%%", with: ""), ns = plain as NSString
            var found: [Int: String] = [:]
            for (index, match) in placeholder.matches(in: plain, range: NSRange(location: 0, length: ns.length)).enumerated() {
                let position = match.range(at: 1).location == NSNotFound ? index + 1 : Int(ns.substring(with: match.range(at: 1)))!
                found[position] = ns.substring(with: match.range(at: 2))
            }
            return found
        }
        for (key, text) in Self.entries where !key.hasPrefix("sport.") {
            XCTAssertEqual(kinds(text), kinds(key), "\(key) => \(text)")
        }
    }
}
