/// Words of up to 3 letters that everyone writes, and short names of the trade. There are few of them, so that they are listed: a small model takes «не и» for `yt b` and leaves
/// `ye b` as it is (the owner, 2026-12-28; benchmarks/short-2026-12-28), while a word of the list whose other reading is no word leaves nothing to guess.
public enum ShortWords {
    public static let limit = 3

    private static let ru: Set<String> = Set("""
    а б в и к о с у я бы во вы да до ее её ей ел же за из им их ко ли мы на не ни но ну об ой он от по со та те то ту ты уж ум ух эй эх ах ага
    без был вам вас ваш все всё где год да дай два две для дом ещё еще его ему ест есть иди или имя как кто лет мне мой моя мою над нам нас наш нет ним них ней нём нем ого оно она они
    ото под при про раз сам сих сто так там твой тем тех том тот три тут тоже уже хоть час чей чем чём что чтоб шаг эта эти это эту мир ок оба обе ибо зря жду жди беру вот вон всю всех
    день дня код лист пока хочу могу буду ща ша пр св шт гы
    """.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count <= limit })

    /// Not listed, being words in both layouts: `her` («рук»), `eat` («Уфе»), `key` («лун»), `tv` («ем»); the model decides them. Nor `vs`, `ns`, `yt`, `lf`: at the start of a line
    /// «мы», «ты», «не», «да» are meant.
    private static let en: Set<String> = Set("""
    a i am an as at be by do go he hi if in is it me my no of oh ok on or so to up us we id ui ux ip pr ci cd qa ai db js ts py os pc ad pm ls rm cp mv gh jq kb
    act add age ago all and any app api are art ask bad bar bed big bit box boy bug but buy can car cat cut css day did doc dog due end env err etc far few fit fix fly for fun get git god got guy
    had has hey him his hit hot how its job kit let log lot low mac man map may mix mod net new nor not now npm oct off old one our out own pay pdf per php pop pro put ram ran raw red rip row
    run sad saw say see set she sir sit six sql ssh sun tab tag tax tea ten the tip too top try two url use via war was way web who why win xml yes yet you zip
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    public static func knows(_ word: String, _ source: LayoutSource) -> Bool {
        (source == .ru ? ru : en).contains(word.lowercased())
    }

    /// The word as typed is of the list and its other reading is not: it stays. The other way round: false. Nil: the list does not tell.
    static func keeps(_ typed: String, _ alternate: String, _ source: LayoutSource) -> Bool? {
        let typedKnown = knows(typed, source), otherKnown = knows(alternate, source.other)
        return typedKnown == otherKnown ? nil : typedKnown
    }

    /// Written on purpose among Russian words, though the other reading is of the list: `vs`; daemonsets, namespaces, events and cronjobs as kubectl names them; a line feed, the
    /// packet filter, a breakpoint, `-ne`, Windows NT, Tk, TikTok, Django, a junior; «афк», «ру», «ин. яз.», UTM marks, «утв.», «ЦУ», «СЗ». The model decides them.
    private static let meant: Set<String> = ["vs", "ds", "ns", "ev", "cj", "lf", "pf", "bp", "ne", "nt", "tk", "tt", "dj", "jr",
                                             "афк", "ру", "ин", "утм", "утв", "цу", "сз"]

    /// Further on in the line: 2 or 3 letters that are a word in the other layout only (`yt` is «не», `ше` is `it`). Single letters are left to the model, and so are the words
    /// people write on purpose (`meant`) and a sign at the end that may be a sign (`j,` is not always «об»).
    static func replaces(_ typed: String, _ alternate: String, _ source: LayoutSource) -> Bool {
        (2...limit).contains(typed.count) && typed.last?.isLetter == true && !meant.contains(typed.lowercased()) && keeps(typed, alternate, source) == false
    }
}
