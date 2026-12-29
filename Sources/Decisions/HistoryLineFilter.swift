import Foundation

/// T5.1: in terminals, Herdr and code editors only lines that read as phrases enter typing history, not commands
/// (decision 52). The line is judged whole: «посмотри scripts/check.sh и сделай git pull» is a phrase,
/// `git commit -m "Исправил запятые"` is a command. A doubtful line is dropped.
///
/// A line is a command when:
/// - shell syntax stands anywhere in it: `|`, `&&`, `$(`, `${`, `$NAME`, a backquote, `>>`, `2>`, `&>`, `<<`;
/// - or code syntax: `{`, `}`, `->`, `=>`, `==`, `!=`, `::`, ` = `, `/*`, `//` after a space, a call `name(`, `;` at the end;
/// - its first word is a known program (`git`, `cd`, `sudo`, `ls`, `npm`, `python3`…) or an assignment `NAME=value`;
/// - its first word starts with a prompt or path sign (`$ # % > / ~ . \ ! :`) or is a flag (`-x`, `--name`).
/// Otherwise it is a phrase when it has three words and more, and words are at least 60 % of the tokens that carry a
/// letter or a digit: a path, a flag or a number inside a phrase is tolerated. One token is never a phrase: a password
/// typed at a `sudo` or `ssh` prompt is a line too.
public enum HistoryLineFilter {
    /// True when the line reads as a phrase, not a command.
    public static func isText(_ line: String) -> Bool {
        let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = tokens.first else { return false }
        if shellSyntax.contains(where: { line.contains($0) }) { return false }
        if line.range(of: #"\$[A-Za-z0-9_]"#, options: .regularExpression) != nil { return false }
        if codeSyntax.contains(where: { line.contains($0) }) { return false }
        if line.range(of: #"(^|\s)//|[A-Za-z_][A-Za-z0-9_]*\(|;\s*$"#, options: .regularExpression) != nil { return false }
        if programs.contains(first) { return false }
        if first.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil { return false }
        if first != "-", let sign = first.first, "$#%>/~.\\!:-".contains(sign) { return false }

        let counted = tokens.filter { $0.contains { $0.isLetter || $0.isNumber } }
        let words = counted.filter(isWord).count
        return words >= 3 && words * 5 >= counted.count * 3
    }

    /// The phrase lines of an input, in order, trimmed.
    public static func textLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter(isText)
    }

    private static let shellSyntax = ["|", "&&", "$(", "${", "`", ">>", "2>", "&>", "<<"]
    private static let codeSyntax = ["{", "}", "->", "=>", "==", "!=", "::", " = ", "/*"]

    /// Programs typed first in a command line. English words that often start a sentence (`set`, `type`, `time`,
    /// `code`, `more`) are left out: a phrase starting with them stays a phrase.
    private static let programs: Set<String> = [
        "sudo", "su", "doas", "cd", "ls", "ll", "pwd", "cat", "head", "tail", "grep", "egrep", "rg", "ag", "find", "fd",
        "sed", "awk", "sort", "uniq", "wc", "tr", "xargs", "tee", "echo", "printf", "export", "unset", "source", "alias",
        "env", "which", "whereis", "man", "rm", "rmdir", "mv", "cp", "ln", "mkdir", "touch", "chmod", "chown", "chgrp",
        "stat", "du", "df", "tar", "zip", "unzip", "gzip", "gunzip", "ssh", "scp", "sftp", "rsync", "curl", "wget",
        "ping", "dig", "nslookup", "traceroute", "nc", "telnet", "git", "gh", "glab", "brew", "apt", "apt-get", "yum",
        "dnf", "pacman", "npm", "npx", "yarn", "pnpm", "bun", "deno", "node", "pip", "pip3", "pipx", "uv", "python",
        "python3", "ruby", "gem", "go", "cargo", "rustc", "swift", "swiftc", "xcodebuild", "xcrun", "xcode-select",
        "make", "cmake", "ninja", "gcc", "clang", "java", "javac", "mvn", "gradle", "docker", "docker-compose", "podman",
        "kubectl", "helm", "terraform", "ansible", "kill", "killall", "pkill", "pgrep", "ps", "top", "htop", "btop",
        "open", "defaults", "launchctl", "osascript", "plutil", "codesign", "security", "spctl", "tccutil", "diskutil",
        "hdiutil", "mdfind", "mdls", "pbcopy", "pbpaste", "caffeinate", "tmux", "vim", "vi", "nvim", "nano", "emacs",
        "subl", "claude", "codex", "herdr", "jq", "yq", "exit", "logout", "clear", "history", "nohup", "bash", "sh",
        "zsh", "fish", "lsof", "netstat", "ifconfig", "networksetup", "scutil", "sw_vers", "uname", "whoami"
    ]

    /// Letters with a hyphen or an apostrophe inside («по-русски», «don't»), quotes and punctuation at the edges.
    private static func isWord(_ token: String) -> Bool {
        let edges = CharacterSet(charactersIn: "«»\"'“”‘’()[]{}.,;:!?…")
        let core = token.trimmingCharacters(in: edges)
        guard let first = core.first, let last = core.last, first.isLetter, last.isLetter else { return false }
        return core.allSatisfy { $0.isLetter || "-'’".contains($0) }
    }
}
