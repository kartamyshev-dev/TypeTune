import Decisions
import Foundation

private struct WordFormsFailure: Error { let failed: [String] }

/// Build 35: the word file that ships with the app.
func checkWordForms() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    guard let forms = WordForms(contentsOf: URL(fileURLWithPath: "Words/ru.bin")) else { throw WordFormsFailure(failed: ["no Words/ru.bin"]) }
    check(forms.count > 1_400_000, "all forms: \(forms.count)")
    for word in ["раскладку", "раскладки", "чата", "промпт", "промпта", "коммитом", "сниппет", "предложи", "туннель", "ещё", "Раскладка"] {
        check(forms.contains(word), "knows «\(word)»")
    }
    check(forms.isOwn("раскладку") && forms.isOwn("промпта") && !forms.isOwn("приброшен") && forms.contains("приброшен"), "the project's own words are told from the big list")
    let spelled = forms.extending(Speller(isWord: { word, _ in word == "проброшен" }, guesses: { _, _ in [] }))
    check(spelled.isRare("приброшен", .ru) && !spelled.isRare("проброшен", .ru) && !spelled.isRare("раскладку", .ru) && !spelled.isRare("word", .en), "rare: only in the big list")
    for word in ["раскадку", "преложи", "пррброшен", "тунель", "ghbdtn", "запретовю", "", "москва"] {
        check(!forms.contains(word), "does not know «\(word)»")
    }
    check(WordForms(contentsOf: URL(fileURLWithPath: "Words/ru-extra.txt")) == nil && WordForms(contentsOf: URL(fileURLWithPath: "none")) == nil,
          "another file is refused")
    // The owner's word: what the system's dictionary alone could not offer.
    let system = Speller(isWord: { word, _ in ["раскачку", "разгадку"].contains(word) }, guesses: { _, _ in [] })
    let head = "то переключает раскадку"
    let before = Candidates.generate(head: head, speller: system), after = Candidates.generate(head: head, speller: forms.extending(system))
    check(before?.candidates.contains { $0.head.hasSuffix("раскладку") } == false && after?.candidates.contains { $0.head.hasSuffix("раскладку") } == true,
          "«раскадку» may become «раскладку»")
    check(Candidates.generate(head: "то переключает раскладку", speller: forms.extending(system))?.real == true, "the right word is known: evidence against a change")
    if !failed.isEmpty { throw WordFormsFailure(failed: failed) }
    return count
}
