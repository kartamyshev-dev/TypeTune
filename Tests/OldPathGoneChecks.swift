import Foundation

/// T9.2: the old path (panels over the app, automatic edits over AX, its own key tap, the poll's suggestions) is gone from the
/// sources, and by decision 75 so are the continuations with the typing history and the picture of the screen they needed. Source invariants, run from the repository root.
func checkOldPathGone() throws -> Int {
    struct Failure: Error { let message: String }
    var count = 0
    func expect(_ value: Bool, _ message: String) throws {
        guard value else { throw Failure(message: message) }
        count += 1
    }
    let fileManager = FileManager.default
    let root = fileManager.currentDirectoryPath
    func text(_ path: String) -> String { (try? String(contentsOfFile: root + "/" + path, encoding: .utf8)) ?? "" }
    try expect(!text("Sources/TypeTuneApp/SystemMode.swift").isEmpty, "run from the repository root")
    for gone in ["Sources/TypeTuneApp/SuggestionPanel.swift", "Sources/TypeTuneApp/KeyType/CompletionAcceptanceController.swift",
                 "Sources/TypeTuneApp/PunctuationShortcut.swift", "Sources/Decisions/KeyType/CompletionPromotionCache.swift",
                 "Sources/Decisions/TypingPrediction.swift", "Sources/Decisions/AutoApplyPolicy.swift",
                 "Sources/Decisions/FieldEdit.swift", "Sources/TypeTuneApp/Continuation", "Sources/Decisions/Completion",
                 "Sources/TypeTuneApp/HistoryRecorder.swift", "Sources/Decisions/TypingHistory.swift"] {
        try expect(!fileManager.fileExists(atPath: root + "/" + gone), "file is gone: " + gone)
    }
    let app = ["SystemMode", "TypeTuneApp", "EditorBridge", "KeyTap", "HerdrScreen", "Interface/Panel"].map { text("Sources/TypeTuneApp/\($0).swift") }.joined()
    for word in ["wholeValue", "SuggestionPanel", "completionKeys", "CompletionAcceptanceController", "EditorBridge(",
                 "continuations.v1", "continuationKeys.v1", "automaticSigns.v1", "scheduleSentence", "offerCompletion",
                 "inlineContinuations", "offerFromKey", "ScreenCaptureKit", "CGRequestScreenCaptureAccess", "typingHistory", "История набора"] {
        try expect(!app.contains(word), "no `\(word)` in the app")
    }
    // What the owner reads: by decision 61 the end of a phrase is his own sign and Enter changes nothing.
    let model = text("Sources/TypeTuneApp/Interface/ModelViews.swift")
    try expect(model.contains("Правка фразы") && !model.contains("на Enter") && !model.contains("сами не ставятся"), "no sign put by itself, nothing done at Enter")
    return count
}
