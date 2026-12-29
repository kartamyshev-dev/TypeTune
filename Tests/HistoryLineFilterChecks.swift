import Decisions

private struct HistoryLineFilterFailure: Error { let failed: [String] }

/// T5.1: in terminals and Herdr only lines that read as phrases enter typing history, not commands.
/// All assertions run; failures are listed.
func checkHistoryLineFilter() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    func command(_ line: String, _ rule: String) { check(!HistoryLineFilter.isText(line), "command: \(rule)") }
    func text(_ line: String, _ rule: String) { check(HistoryLineFilter.isText(line), "text: \(rule)") }

    // Commands: a known program first, shell syntax anywhere, a path, a flag or a prompt sign first.
    command("git commit -m \"Исправил запятые в заголовке\"", "git with a Russian message")
    command("cd ~/git/TypeTune", "cd")
    command("sudo rm -rf /tmp/старая папка", "sudo")
    command("ls -la ~/Library/Application Support", "ls")
    command("python3 -m http.server 8000", "python3")
    command("npm install --save-dev typescript", "npm")
    command("kubectl get pods -n prod", "kubectl")
    command("cat отчёт.txt | grep ошибка | wc -l", "a pipeline")
    command("найди все файлы старше недели и удали их && покажи итог", "&& in Russian words")
    command("покажи, что лежит в $HOME и сколько там места", "a variable")
    command("удали файлы из $(ls старые) и напиши мне", "a substitution")
    command("/usr/local/bin/python3 script.py --verbose", "a path first")
    command("./scripts/check.sh --models", "a script")
    command("~/git/TypeTune", "a path alone")
    command("--force-with-lease origin main", "a flag first")
    command("FOO=bar swift build -c release", "an environment assignment")
    command("/review посмотри последний коммит", "a slash command")
    command("unknowncmd --flag value /some/path", "few words among flags and paths")
    command("Hunter2!", "one token, a password at a prompt")
    command("let total = items.reduce(0, +)", "an assignment and a call")
    command("func record(_ text: String) -> Outcome {", "a declaration")
    command("if a == b { return }", "a comparison in braces")
    command("print(\"Привет, мир\")", "a call with a Russian string")
    command("// TODO: поправить это позже, когда будет время", "a comment")
    command("да нет", "two words")
    command("", "an empty line")

    // Phrases, Russian for agents above all.
    text("посмотри scripts/check.sh и сделай git pull", "a phrase with a path and git inside")
    text("сделай, пожалуйста, ревью T5.1 и напиши отчёт по-русски", "a request to an agent")
    text("добавь флаг --verbose в скрипт сборки и перезапусти", "a phrase with a flag inside")
    text("Почему тест падает только на Mac, а на Linux проходит?", "a question")
    text("- да, давай так и сделаем", "a list dash")
    text("в 15:30 созвон, подготовь 3 вопроса по плану", "times and numbers")
    text("please fix the failing test before release", "English prose")
    text("проверь (если не сложно) ссылку https://github.com/x/y и ответь", "brackets and a link")

    check(HistoryLineFilter.textLines("git status\nпочему ветка отстаёт от main?\n  ls -la\n") ==
          ["почему ветка отстаёт от main?"], "only the phrase of three lines")
    check(HistoryLineFilter.textLines("  сделай ревью и напиши отчёт  \r\n").first == "сделай ревью и напиши отчёт",
          "a kept line is trimmed")
    check(HistoryLineFilter.textLines("cd ~\nmake").isEmpty, "no phrase, nothing kept")

    if !failed.isEmpty { throw HistoryLineFilterFailure(failed: failed) }
    return count
}
