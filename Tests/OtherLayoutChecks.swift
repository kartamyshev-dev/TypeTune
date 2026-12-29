import Decisions
import Foundation

/// With «Раскладка» off a word left in the other layout is not touched; a word of its own layout is.
func checkOtherLayout() throws -> Int {
    var checks = 0
    var failed: [String] = []
    func check(_ passed: Bool, _ name: String) {
        checks += 1
        if !passed { failed.append(name) }
    }
    // Pairs as the RussianWin and ABC keys give them, written by hand.
    let pairs = ["ghbdtn": "привет", "rfr": "как", "xfnf?": "чата,", "pyf.": "знаю", "z": "я", "а": "f", "любю": "k.,.", "раскадку": "hfcrflre", "hello": "руддщ"]
    let known: Set<String> = ["привет", "как", "чата", "знаю", "я", "а", "f", "k", "z", "hello"]
    func reads(_ word: String) -> Bool { OtherLayout.reads(word, translation: { pairs[$0] }, knows: known.contains) }

    check(reads("ghbdtn") && reads("rfr"), "a word of the other layout")
    check(reads("xfnf?"), "a comma of the other layout at the word is a sign, not a letter")
    check(reads("pyf."), "«ю» on the dot key is a letter of the word")
    check(!reads("а"), "a word known as typed is of its own layout, whatever its keys give in the other")
    check(!reads("любю"), "signs around one letter are no word")
    check(!reads("раскадку") && !reads("hello"), "a typo and a word of this layout stay with their own checks")
    check(!reads("слово"), "no translation")

    check(OtherLayout.ends("я pyf.", reads: reads) && OtherLayout.ends("ghbdtn а а а", reads: reads), "among the last four words")
    check(!OtherLayout.ends("ghbdtn а а а а", reads: reads) && !OtherLayout.ends("", reads: reads), "further back it is past")
    // A whole line in the other layout.
    let keys: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("qwertyuiop[]asdfghjkl;'zxcvbnm,.", "йцукенгшщзхъфывапролджэячсмитьбю"))
    func turn(_ word: String) -> String? { let out = word.compactMap { keys[$0] }; return out.count == word.count ? String(out) : nil }
    let words: Set<String> = ["ты", "уже", "из", "дома", "привет", "как", "дела", "git", "status", "make"]
    func whole(_ line: String) -> String? { OtherLayout.whole(line, translation: turn, knows: words.contains) }
    check(whole("ns e;t dstf[k bp ljvf") == "ты уже выеахл из дома", "the live run's phrase, a slip in it")
    check(whole("ghbdtn rfr ltkf") == "привет как дела", "all words known")
    check(whole("ghbdtn rfr 10 - ltkf") == "привет как 10 - дела", "a number and a dash stay")
    check(whole("git status") == nil && whole("make ltkf") == nil, "commands and mixed lines stay")
    check(whole("ghbdtn") == nil && whole("abc def ghi") == nil, "one word, or no words of the other layout")
    guard failed.isEmpty else { throw NSError(domain: "OtherLayoutChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: failed.joined(separator: "; ")]) }
    return checks
}
