import Accelerate
import Decisions
import Foundation
import llama

/// T8.3: a phrase of several words with the probability of each word, for `CompletionGate`. Greedy, one
/// sequence. The old one-word path (`continuation`) is untouched and stays the baseline.
extension LocalModel {
    public struct PhraseTiming: Sendable {
        public var promptTokens = 0
        public var generatedTokens = 0
        public var promptMs = 0.0
        public var totalMs = 0.0
        public init(promptTokens: Int = 0, generatedTokens: Int = 0, promptMs: Double = 0, totalMs: Double = 0) {
            self.promptTokens = promptTokens
            self.generatedTokens = generatedTokens
            self.promptMs = promptMs
            self.totalMs = totalMs
        }
    }

    /// Up to `maxWords` words after `prompt` (what `CompletionPrompt.build` returned, ending at the caret).
    /// `.nextWord`: the first token starts a new word; `.completeWord`: it continues the typed word, and the
    /// first returned word is the rest of it. Generation stops after a word whose probability is below
    /// `stopBelow`: the gate would cut the phrase there anyway. A word cut by the token limit is dropped.
    public func phrase(prompt: String, trigger: CompletionTrigger, maxWords: Int, stopBelow: Double = 0,
                       timing: UnsafeMutablePointer<PhraseTiming>? = nil,
                       checkCancellation: () throws -> Void = {}) throws -> [GeneratedWord] {
        try checkCancellation()
        let started = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6 }
        var text = prompt
        if case .nextWord = trigger, text.last == " " { text.removeLast() }
        var tokens = try tokenize("\n" + text)
        // Token healing: the typed ending of the word is split into tokens in a way the model rarely saw. Take
        // the last token off and let the model choose a token which starts with its bytes.
        var healed = [UInt8]()
        if case .completeWord = trigger, tokens.count > 1, let last = tokens.last, let bytes = rawBytes(for: last),
           !bytes.isEmpty {
            healed = bytes
            tokens.removeLast()
        }
        let maxTokens = 40
        guard tokens.count + maxTokens <= Self.capacity else { return [] }
        let ctx = context
        let memory = llama_get_memory(ctx)
        // At least the last token is read again: its answer is needed.
        var common = keepsPrompt ? min(zip(tokens, held).prefix { $0 == $1 }.count, tokens.count - 1) : 0
        if common == 0 || !llama_memory_seq_rm(memory, 0, Int32(common), -1) {
            llama_memory_clear(memory, false)
            common = 0
        }
        held = Array(tokens[..<common])
        var pending: [llama_token] = []
        defer { if !keepsPrompt { llama_memory_clear(memory, true); held = [] } }
        guard let batch = llama_batch_ext_init(ctx) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        func add(_ id: llama_token, at index: Int, output: Bool) throws {
            var position = Int32(index)
            let slot = llama_batch_ext_add_token(batch, 0, id)
            guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position),
                  llama_batch_ext_set_output_logits(batch, slot, output) else { throw InferenceError.evaluation }
            pending.append(id)
        }
        func decode() throws {
            try checkCancellation()
            guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                llama_memory_clear(memory, true)
                held = []
                throw InferenceError.evaluation
            }
            held += pending
            pending = []
            try checkCancellation()
        }
        let count = Int(llama_vocab_n_tokens(vocab))
        guard count > 0 else { throw InferenceError.evaluation }
        for i in common..<tokens.count {
            try add(tokens[i], at: i, output: i == tokens.count - 1)
            // A long head goes in parts: the layout of the first word has the same GPU, and a key may cancel the rest (what was read stays).
            if keepsPrompt, pending.count == 128, i < tokens.count - 1 {
                try decode()
                llama_batch_ext_clear(batch)
            }
        }
        try decode()
        // The prompt alone, read ahead of the first letters.
        guard maxWords > 0 else { return [] }
        let promptMs = elapsed()

        var words = [(bytes: [UInt8], logprob: Double)]()
        var complete = false
        var generated = 0
        var first = true
        stepping: for depth in 0..<maxTokens {
            guard let logits = llama_get_logits_ith(ctx, -1) else { throw InferenceError.evaluation }
            let row = UnsafeBufferPointer(start: logits, count: count)
            let id: llama_token
            var healedPiece: [UInt8]?
            var healedLogprob = 0.0
            if first, !healed.isEmpty {
                guard let choice = healedChoice(row, prefix: healed) else { return [] }
                id = choice.token
                healedPiece = Array(choice.bytes.dropFirst(healed.count))
                healedLogprob = choice.logprob
            } else if first {
                let spaceFirst: Bool
                if case .nextWord = trigger { spaceFirst = true } else { spaceFirst = false }
                let ranked = TokenSampler.rank(logits: row) { token in
                    guard !llama_vocab_is_control(vocab, token), !llama_vocab_is_eog(vocab, token),
                          let byte = rawBytes(for: token)?.first else { return false }
                    return spaceFirst ? byte == 32 : !" \r\n\t.,!?;:".utf8.contains(byte)
                }
                guard let top = ranked.first else { return [] }
                id = top
            } else {
                guard let top = TokenSampler.greedy(logits: row) else { throw InferenceError.evaluation }
                id = top
            }
            let logprob = healedPiece == nil ? Self.logProbability(of: Int(id), in: row) : healedLogprob
            if llama_vocab_is_eog(vocab, id) || llama_vocab_is_control(vocab, id) { complete = true; break }
            guard let piece = healedPiece ?? rawBytes(for: id) else { break }
            if piece.contains(10) || piece.dropFirst().contains(32) { complete = true; break }
            generated += 1
            if first || piece.first == 32 {
                if !first, words.count == maxWords { complete = true; break }
                if !first, let last = words.last, last.logprob < log(max(stopBelow, 1e-9)), stopBelow > 0 {
                    complete = true; break
                }
                words.append((piece, logprob))
            } else {
                words[words.count - 1].bytes += piece
                // A mark after the word is another decision: it does not make the word less certain.
                if !Self.isMark(piece) { words[words.count - 1].logprob += logprob }
            }
            first = false
            if let text = String(bytes: words[words.count - 1].bytes, encoding: .utf8),
               let end = text.last, ".!?…".contains(end) { complete = true; break stepping }
            if depth + 1 == maxTokens { break }
            llama_batch_ext_clear(batch)
            try add(id, at: tokens.count + depth, output: true)
            try decode()
        }
        if !complete, !words.isEmpty { words.removeLast() }
        // The caller's space already stands before the first word.
        if case .nextWord = trigger, !words.isEmpty, words[0].bytes.first == 32 { words[0].bytes.removeFirst() }
        timing?.pointee = PhraseTiming(promptTokens: tokens.count, generatedTokens: generated,
                                       promptMs: promptMs, totalMs: elapsed())
        return words.compactMap { entry in
            guard let word = String(bytes: entry.bytes, encoding: .utf8) else { return nil }
            return GeneratedWord(text: word, logprob: entry.logprob)
        }
    }

    /// Among the tokens which start with the typed bytes, the likeliest which goes on; its probability is taken
    /// among the tokens which start with the typed bytes, so it reads "given these letters".
    private func healedChoice(_ row: UnsafeBufferPointer<Float>, prefix: [UInt8])
        -> (token: llama_token, bytes: [UInt8], logprob: Double)? {
        let table = pieceTable()
        var best: (token: llama_token, bytes: [UInt8], logit: Float)?
        var logits = [(Float, Int)]()
        var maximum = -Float.infinity
        for (index, bytes) in table.enumerated() where bytes.count >= prefix.count && bytes[0] == prefix[0]
            && bytes.starts(with: prefix) {
            let token = llama_token(index)
            if llama_vocab_is_control(vocab, token) || llama_vocab_is_eog(vocab, token) { continue }
            logits.append((row[index], index))
            maximum = max(maximum, row[index])
            if bytes.count > prefix.count, best == nil || row[index] > best!.logit { best = (token, bytes, row[index]) }
        }
        guard let best, maximum.isFinite else { return nil }
        let sum = logits.reduce(0.0) { $0 + Double(Foundation.exp($1.0 - maximum)) }
        return (best.token, best.bytes, Double(best.logit - maximum) - Foundation.log(sum))
    }

    /// Bytes of every token, built once: the first healing request pays for it.
    package func pieceTable() -> [[UInt8]] {
        if pieces.isEmpty {
            let count = Int(llama_vocab_n_tokens(vocab))
            pieces = (0..<count).map { rawBytes(for: llama_token($0)) ?? [] }
        }
        return pieces
    }

    private static func isMark(_ piece: [UInt8]) -> Bool {
        piece.allSatisfy { ".,!?;:".utf8.contains($0) } || piece == [0xE2, 0x80, 0xA6]
    }

    /// log softmax of one entry, over the whole vocabulary.
    static func logProbability(of index: Int, in logits: UnsafeBufferPointer<Float>) -> Double {
        guard let base = logits.baseAddress, !logits.isEmpty else { return -.infinity }
        var maximum: Float = 0
        vDSP_maxv(base, 1, &maximum, vDSP_Length(logits.count))
        var shifted = [Float](repeating: 0, count: logits.count)
        var offset = -maximum
        vDSP_vsadd(base, 1, &offset, &shifted, 1, vDSP_Length(logits.count))
        var n = Int32(logits.count)
        vvexpf(&shifted, shifted, &n)
        var sum: Float = 0
        vDSP_sve(shifted, 1, &sum, vDSP_Length(logits.count))
        return Double(logits[index] - maximum) - Double(Foundation.log(sum))
    }
}
