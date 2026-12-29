// Adapted from KeyType CorrectionTargeting.swift, 21df2cc1.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
enum CodeContext {
    // Adapted from KeyType CorrectionTargeting.hasCodeIdentifierBoundary.
    // Match a declaration at the line start, including indented code. "let" alone
    // also starts ordinary English requests, so require declaration syntax there.
    static func inDeclaration(_ context: String) -> Bool {
        let keyword = context.drop(while: \.isWhitespace).prefix(while: { !$0.isWhitespace })
        switch keyword {
        case "const", "var", "func", "enum", "struct", "def": return true
        case "let": return context.contains("=") || context.contains(":")
        default: return false
        }
    }
}
