import Foundation

// strings.json holds every text the user sees. The English text is the key.
private let translations: [String: [String: String]] = {
    guard let file = Bundle.main.url(forResource: "strings", withExtension: "json"), let data = try? Data(contentsOf: file) else { return [:] }
    return (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
}()

let language: String = {
    if let set = ProcessInfo.processInfo.environment["VAULTCAGE_LANG"], !set.isEmpty { return set }
    let known = Locale.preferredLanguages.compactMap { $0.split(separator: "-").first.map(String.init) }
    return known.first { ["en", "ru", "zh"].contains($0) } ?? "en"
}()

var vaultName = "Vault"

func T(_ text: String, _ n: Any = "") -> String {
    (translations[text]?[language] ?? text)
        .replacingOccurrences(of: "{path}", with: "~/" + vaultName)
        .replacingOccurrences(of: "{v}", with: vaultName)
        .replacingOccurrences(of: "{n}", with: "\(n)")
}
