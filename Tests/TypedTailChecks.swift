import Decisions

private struct TypedTailFailure: Error { let failed: [String] }

/// The end of a typed line, for suggestions where the field cannot be read: when a letter was typed, and when it is another line.
func checkTypedTail() throws -> Int {
    var failed: [String] = []
    var count = 0
    func check(_ condition: Bool, _ rule: String) {
        count += 1
        if !condition { failed.append(rule); print("  FAIL \(rule)") }
    }
    let words = "мы завтра едем смотреть дом у озера и берём с собой лодку "
    let long = String(repeating: words, count: 6)
    // A look after every letter, and after every fifth (looks come every 180 ms).
    for step in [1, 5] {
        let looks = stride(from: 0, through: long.count, by: step).map { TypedTail(String(long.prefix($0)), run: 3) }
        let missed = zip(looks, looks.dropFirst()).filter { !$1.grew(from: $0) }.count
        check(missed == 0, "every letter of a message of \(long.count) is a letter typed, \(step) at a time: missed \(missed)")
    }
    let start = TypedTail(String(long.prefix(250)), run: 3)
    check(!start.grew(from: start), "nothing typed")
    let dashes = TypedTail(String(repeating: "=", count: 250), run: 3)
    check(!dashes.grew(from: dashes), "nothing typed after a long row of one sign")
    check(!TypedTail(String(long.prefix(249)), run: 3).grew(from: start), "a letter erased")
    check(!TypedTail(String(long.prefix(262)), run: 3).grew(from: start), "a whole suggestion taken is not typing")
    check(!TypedTail(String(long.prefix(200)) + "," + long.dropFirst(200).prefix(51), run: 3).grew(from: start), "a comma put into the line")
    check(!TypedTail("д", run: 4).grew(from: TypedTail("привет", run: 3)), "the first letter of another line")
    check(TypedTail("д", run: 4).grew(from: TypedTail("", run: 4)), "the first letter")
    check(TypedTail("да", run: 4).grew(from: TypedTail("", run: 3)), "the first letters after a click into an empty line")
    // The same letters after the line was forgotten: a message sent and begun again between two looks.
    check(!TypedTail("даа", run: 4).grew(from: TypedTail("да", run: 3)), "another line that goes on like the one before")

    check(TypedTail("", run: 3).isNew(after: nil) && TypedTail("п", run: 3).isNew(after: TypedTail("", run: 3)), "a message begins")
    check(!TypedTail("при", run: 3).isNew(after: TypedTail("пр", run: 3)), "a message goes on")
    check(!TypedTail(String(long.prefix(251)), run: 3).isNew(after: start), "a long message goes on")
    // «да» sent, «я» typed in another chat before the next look: what was read for the first is not for the second.
    check(TypedTail("я", run: 4).isNew(after: TypedTail("да", run: 3)), "a short message after a short one")
    check(TypedTail("ну вот и всё", run: 4).isNew(after: TypedTail("ну вот", run: 3)), "a longer message after a short one")
    if !failed.isEmpty { throw TypedTailFailure(failed: failed) }
    return count
}
