import Accelerate
import Decisions
import Foundation
import llama

public enum InferenceError: Error, LocalizedError {
    case load, tokenization, evaluation

    public var errorDescription: String? {
        switch self {
        case .load: "Не удалось открыть модель. Выберите локальный файл GGUF."
        case .tokenization: "Фрагмент не помещается в контекст модели. Попробуйте более короткую фразу."
        case .evaluation: "Модель не смогла сравнить варианты. Исходный текст сохранён."
        }
    }
}

public struct Prediction: Encodable, Sendable {
    public let choice: LayoutChoice
    public let delta: Double
}

/// Byte fragments can end halfway through a UTF-8 scalar. Only expose a word
/// after a confirmed boundary, never an unfinished tail at the token limit.
package struct CompletionWord {
    private let input: Continuation
    private var pending = [UInt8]()
    private var atStart = true
    package private(set) var result: String?

    package init(input: Continuation) { self.input = input }

    package mutating func finish() {
        guard let word = String(bytes: pending, encoding: .utf8), input.permits(word: word) else { return }
        result = word
    }

    /// Returns true when the decoder should stop.
    package mutating func append(_ bytes: [UInt8]) -> Bool {
        for byte in bytes {
            if atStart {
                guard byte == 32 else { return true }
                atStart = false
            } else if " \r\n.,!?;:".utf8.contains(byte) {
                finish()
                return true
            } else {
                guard pending.count < 48 else { return true }
                pending.append(byte)
            }
        }
        // Cotabby LlamaRuntimeCore.swift:400-414 (0a7bf97f): stop on an
        // irreversible verdict from the accumulated output. A valid partial
        // word must still wait for a boundary. A split scalar needs more bytes.
        if !pending.isEmpty, let prefix = String(bytes: pending, encoding: .utf8) {
            return !input.permits(word: prefix)
        }
        return false
    }
}

/// Owned by one serial caller. Context and KV state never cross requests.
public final class LocalModel {
    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()
    /// Once for the process, whichever model comes first.
    static func startBackend() { _ = backend }
    package static let capacity = 1024
    // Bound the recurrent states and scratch space on unified memory.
    private static let width = 16
    private static let microbatch = 256
    private static let outputBudget = 128
    package let model: OpaquePointer
    package let context: OpaquePointer
    package let vocab: OpaquePointer
    /// Bytes of every token, filled on first use by token healing (PhraseGeneration.swift).
    package var pieces: [[UInt8]] = []

    /// Continuations: the tokens the memory still holds from the request before. The conversation at the head of a prompt is read once, not at every pause.
    package var held: [llama_token] = []
    package let keepsPrompt: Bool

    public init(url: URL, keepsPrompt: Bool = false) throws {
        self.keepsPrompt = keepsPrompt
        guard url.isFileURL, url.pathExtension.lowercased() == "gguf",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw InferenceError.load }
        _ = Self.backend
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 99
        guard let model = llama_model_load_from_file(url.path, modelParams) else { throw InferenceError.load }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(Self.capacity)
        params.n_seq_max = UInt32(Self.width)
        params.kv_unified = true
        params.n_batch = params.n_ctx
        params.n_ubatch = UInt32(Self.microbatch)
        // A sliding window kept whole can be cut back to the common beginning.
        params.swa_full = params.swa_full || keepsPrompt
        guard let vocab = llama_model_get_vocab(model),
              let ctx = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw InferenceError.load
        }
        self.model = model
        self.vocab = vocab
        self.context = ctx
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    package func tokenize(_ text: String) throws -> [llama_token] {
        var ids = [llama_token](repeating: 0, count: Self.capacity)
        // Gemma was trained with its first token before every text, Qwen without one.
        let count = llama_tokenize(vocab, text, Int32(text.utf8.count), &ids, Int32(Self.capacity), llama_vocab_get_add_bos(vocab), false)
        guard count > 0 else { throw InferenceError.tokenization }
        return Array(ids.prefix(Int(count)))
    }

    public func predict(_ input: LayoutInput) throws -> Prediction {
        let scores = try compare(LayoutOptions(last: input).lines) { try Task.checkCancellation() }
        let delta = scores[1] - scores[0]
        guard let choice = LayoutChoice.decide(delta: delta) else { throw InferenceError.evaluation }
        return Prediction(choice: choice, delta: delta)
    }

    public func rank(_ options: LayoutOptions, checkCancellation: () throws -> Void) throws -> LayoutDecision {
        var scanned = 0
        let options = try options.includingLetters { word in
            if scanned.isMultiple(of: 32) { try checkCancellation() }
            scanned += 1
            // A word-initial space changes BPE boundaries. Prefer fewer pieces
            // in either representation, with a deterministic token-ID tie break.
            let plain = try tokenize(word)
            let spaced = try tokenize(" " + word)
            let count = min(plain.count, spaced.count)
            let rank = min(plain.count == count ? plain.max() ?? .max : .max,
                           spaced.count == count ? spaced.max() ?? .max : .max)
            return (count, Int(rank))
        }
        let scores = try compare(options.lines, checkCancellation: checkCancellation)
        guard let result = options.decide(scores: scores) else { throw InferenceError.evaluation }
        return result
    }

    public func rank(_ signs: SignEdits, checkCancellation: () throws -> Void) throws -> SignEdits.Ranking? {
        guard signs.candidates.count > 1 else { return nil }
        let scores = try compare(signs.candidates, checkCancellation: checkCancellation)
        guard let result = signs.rank(scores: scores) else { throw InferenceError.evaluation }
        return result
    }

    /// Bench only: the token count the spelling ablation ranks variants by.
    public func tokenCount(_ text: String) throws -> Int { try tokenize(text).count }

    /// The same framing and sum of log-probabilities as every app comparison (benches; commas while typing, G9).
    /// `closed: false` drops the final "\n" for a line that is still being typed.
    /// The decodes of one comparison that are finished, kept by the caller across attempts: a comparison that was stopped between decodes
    /// and asked again with the same lines goes on from the next decode (T6.3: a typo batch put back after a layout decision does not
    /// start over). The lines must be the same; if they are not, the progress is dropped.
    public final class ScoreProgress: @unchecked Sendable {
        fileprivate var lines: [String] = []
        fileprivate var results: [Double] = []
        public init() {}
        /// Lines finished so far.
        public var done: Int { results.count }
    }

    /// `maxRows`: at most that many lines in one decode (the cancellation is checked between decodes, so a job that is asked to stop
    /// waits for one decode of `maxRows` lines, not of `width`). Nil: the engine's own `width`.
    public func scores(_ lines: [String], closed: Bool = true, maxRows: Int? = nil, progress: ScoreProgress? = nil,
                       checkCancellation: () throws -> Void = {}) throws -> [Double] {
        try compare(lines, closed: closed, maxRows: maxRows, progress: progress, checkCancellation: checkCancellation)
    }

    /// Bench only (G8): continue `context` with up to `words` whole words in `1 + samples`
    /// sequences that share the prompt: sequence 0 is greedy, the others sample with
    /// temperature and top-k from a seeded generator. Returns raw text after the context.
    public func continuations(_ context: String, samples: Int, words: Int, temperature: Float = 0.8,
                              topK: Int = 40, seed: UInt64 = 1) throws -> [String] {
        let prompt = try tokenize("\n" + context)
        let maxTokens = 24
        let width = 1 + samples
        guard prompt.count + maxTokens <= Self.capacity, width <= Self.width else { throw InferenceError.tokenization }
        let ctx = self.context
        let memory = llama_get_memory(ctx)
        llama_memory_clear(memory, false)
        defer { llama_memory_clear(memory, true) }
        guard let batch = llama_batch_ext_init(ctx) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        func add(_ id: llama_token, to sequence: Int, at index: Int, output: Bool) throws {
            var position = Int32(index)
            let slot = llama_batch_ext_add_token(batch, Int32(sequence), id)
            guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position),
                  llama_batch_ext_set_output_logits(batch, slot, output) else { throw InferenceError.evaluation }
        }
        let count = Int(llama_vocab_n_tokens(vocab))
        var state = seed &+ 0x9E37_79B9_7F4A_7C15
        func random() -> Double {  // SplitMix64
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        // The context ends at a word boundary: the first piece must start a new word or a mark,
        // never continue the last typed word.
        let starts: Set<UInt8> = [32, 44, 46, 63, 33, 58, 59]
        func pick(_ row: Int32, greedy: Bool, first: Bool = false) throws -> llama_token {
            guard let logits = llama_get_logits_ith(ctx, row) else { throw InferenceError.evaluation }
            let buffer = UnsafeBufferPointer(start: logits, count: count)
            if first {
                var ranked = Array(0..<count).sorted { buffer[$0] > buffer[$1] }.prefix(512).map { llama_token($0) }
                ranked = ranked.filter { !llama_vocab_is_control(vocab, $0) && (rawBytes(for: $0)?.first).map(starts.contains) == true }
                guard !ranked.isEmpty else { throw InferenceError.evaluation }
                if greedy { return ranked[0] }
                let top = Array(ranked.prefix(topK))
                let maximum = buffer[Int(top[0])]
                let weights = top.map { Double(Foundation.exp((buffer[Int($0)] - maximum) / temperature)) }
                var r = random() * weights.reduce(0, +)
                for (k, w) in weights.enumerated() { r -= w; if r <= 0 { return top[k] } }
                return top.last!
            }
            if greedy {
                guard let id = TokenSampler.greedy(logits: buffer) else { throw InferenceError.evaluation }
                return id
            }
            var top = [(id: llama_token, logit: Float)]()
            for i in 0..<count {
                let value = buffer[i]
                if top.count < topK { top.append((llama_token(i), value)); if top.count == topK { top.sort { $0.logit > $1.logit } } }
                else if value > top[topK - 1].logit {
                    top[topK - 1] = (llama_token(i), value)
                    var j = topK - 1
                    while j > 0, top[j].logit > top[j - 1].logit { top.swapAt(j, j - 1); j -= 1 }
                }
            }
            // Control tokens are dropped after top-k: one check per candidate, not per vocabulary entry.
            top = top.filter { !llama_vocab_is_control(vocab, $0.id) }
            guard !top.isEmpty else { return try pick(row, greedy: true) }
            let maximum = top.map(\.logit).max() ?? 0
            let weights = top.map { Double(Foundation.exp(($0.logit - maximum) / temperature)) }
            var r = random() * weights.reduce(0, +)
            for (k, w) in weights.enumerated() { r -= w; if r <= 0 { return top[k].id } }
            return top.last!.id
        }
        for (i, id) in prompt.enumerated() { try add(id, to: 0, at: i, output: i == prompt.count - 1) }
        guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
        var next = try (0..<width).map { try pick(-1, greedy: $0 == 0, first: true) }
        for s in 1..<width { llama_memory_seq_cp(memory, 0, Int32(s), -1, -1) }
        var bytes = Array(repeating: [UInt8](), count: width)
        var live = Array(0..<width)
        for depth in 0..<maxTokens {
            llama_batch_ext_clear(batch)
            var remaining = [Int]()
            for (seq, id) in zip(live, next) {
                guard !llama_vocab_is_eog(vocab, id), !llama_vocab_is_control(vocab, id),
                      let piece = rawBytes(for: id), !piece.contains(10) else { continue }
                bytes[seq] += piece
                let spaces = bytes[seq].dropFirst().filter { $0 == 32 }.count
                guard spaces <= words, depth + 1 < maxTokens else { continue }
                try add(id, to: seq, at: prompt.count + depth, output: true)
                remaining.append(seq)
            }
            guard !remaining.isEmpty else { break }
            guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
            live = remaining
            next = try live.indices.map { try pick(Int32($0), greedy: live[$0] == 0) }
        }
        return bytes.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Decode one whole word. The caller owns the space between it and the context.
    public func continuation(_ context: String, checkCancellation: () throws -> Void) throws -> String? {
        try generate(context, branching: false, checkCancellation: checkCancellation).first
    }

    /// The greedy completion stays first. If it is invalid, no branch may replace it.
    public func continuationCandidates(_ context: String, checkCancellation: () throws -> Void) throws -> [String] {
        try generate(context, branching: true, checkCancellation: checkCancellation)
    }

    // Adapted from KeyType ConstrainedGeneration.swift:70-137, revision
    // 21df2cc1f5271d3712d567e3c2491ac09174caf3. Split only at the root and
    // advance the surviving sequences in one batch per step.
    // Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
    private func generate(_ context: String, branching: Bool,
                          checkCancellation: () throws -> Void) throws -> [String] {
        try checkCancellation()
        guard context.utf16.count <= 192 else { return [] }
        let line = context.last == " " ? context : context + " "
        guard let input = Continuation(context: line, source: .ru) ?? Continuation(context: line, source: .en)
        else { return [] }

        let limit = 12
        let prompt = try tokenize("\n" + input.context.dropLast())
        guard prompt.count + limit <= Self.capacity else { return [] }
        let ctx = self.context
        let memory = llama_get_memory(ctx)
        llama_memory_clear(memory, false)
        defer { llama_memory_clear(memory, true) }
        guard let batch = llama_batch_ext_init(ctx) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }

        func add(_ id: llama_token, to sequence: Int, at index: Int, output: Bool) throws {
            var position = Int32(index)
            let slot = llama_batch_ext_add_token(batch, Int32(sequence), id)
            guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position),
                  llama_batch_ext_set_output_logits(batch, slot, output) else { throw InferenceError.evaluation }
        }
        let count = Int(llama_vocab_n_tokens(vocab))
        guard count > 0 else { throw InferenceError.evaluation }
        func decode() throws {
            try checkCancellation()
            guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
            try checkCancellation()
        }
        func sample(_ row: Int32) throws -> llama_token {
            guard let logits = llama_get_logits_ith(ctx, row),
                  let id = TokenSampler.greedy(logits: UnsafeBufferPointer(start: logits, count: count))
            else { throw InferenceError.evaluation }
            return id
        }
        for (i, id) in prompt.enumerated() {
            try add(id, to: 0, at: i, output: i == prompt.count - 1)
        }
        try decode()
        let first = try sample(-1)
        guard !llama_vocab_is_eog(vocab, first), !llama_vocab_is_control(vocab, first),
              let firstBytes = rawBytes(for: first), firstBytes.first == 32 else { return [] }
        var roots = [first]
        if branching, prompt.count + 2 * limit <= Self.capacity, let logits = llama_get_logits_ith(ctx, -1) {
            let ranked = TokenSampler.rank(logits: UnsafeBufferPointer(start: logits, count: count)) { id in
                !llama_vocab_is_control(vocab, id) && !llama_vocab_is_eog(vocab, id) && rawBytes(for: id)?.first == 32
            }
            for token in ranked where token != first {
                if let original = String(bytes: firstBytes, encoding: .utf8), let bytes = rawBytes(for: token),
                   String(bytes: bytes, encoding: .utf8)?.lowercased() == original.lowercased() { continue }
                llama_memory_seq_cp(memory, 0, Int32(roots.count), -1, -1)
                roots.append(token)
                break
            }
        }

        var words = Array(repeating: CompletionWord(input: input), count: roots.count)
        var live = Array(roots.indices)
        var next = roots
        for depth in 0..<limit {
            try checkCancellation()
            llama_batch_ext_clear(batch)
            var remaining = [Int]()
            for (branch, id) in zip(live, next) {
                if llama_vocab_is_eog(vocab, id) {
                    words[branch].finish()
                } else if !llama_vocab_is_control(vocab, id), let bytes = rawBytes(for: id),
                          !words[branch].append(bytes), depth + 1 < limit {
                    try add(id, to: branch, at: prompt.count + depth, output: true)
                    remaining.append(branch)
                    continue
                }
                if branch == 0 && words[0].result == nil { return [] }
            }
            guard !remaining.isEmpty else { break }
            try decode()
            live = remaining
            next = try live.indices.map { try sample(Int32($0)) }
        }
        try checkCancellation()
        guard let main = words[0].result else { return [] }
        guard words.count == 2, let other = words[1].result, other.lowercased() != main.lowercased() else {
            return [main]
        }
        return [main, other]
    }

    // KeyType LlamaTokenizer.swift, 21df2cc1. Bounded for single-word generation.
    // Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
    package func rawBytes(for tokenID: llama_token) -> [UInt8]? {
        var buffer = [CChar](repeating: 0, count: 64)
        let result = buffer.withUnsafeMutableBufferPointer { buf in
            llama_token_to_piece(vocab, tokenID, buf.baseAddress, Int32(buf.count), 0, false)
        }
        guard result > 0, result <= buffer.count else { return nil }
        return buffer.prefix(Int(result)).map { UInt8(bitPattern: $0) }
    }

    private func compare(_ lines: [String], closed: Bool = true, maxRows: Int? = nil, progress: ScoreProgress? = nil,
                         checkCancellation: () throws -> Void) throws -> [Double] {
        try checkCancellation()
        let tokens = try lines.map { try tokenize("\n" + $0 + (closed ? "\n" : "")) }
        let shared = Self.commonTokenPrefix(tokens).count
        if tokens.allSatisfy({ $0.count == shared }) { return Array(repeating: 0, count: tokens.count) }
        guard shared > 0, tokens.allSatisfy({ $0.count > shared }) else { throw InferenceError.tokenization }
        defer { llama_memory_clear(llama_get_memory(context), true) }
        // A byte snapshot never leaves the current comparison. Leave the last
        // common token for the per-branch batch to score the first difference.
        if shared >= 8, tokens.count > 4,
           let snapshot = try captureSequenceState(tokens[0].prefix(shared - 1), checkCancellation) {
            do {
                return try scoreAll(tokens, lines: lines, shared: shared, snapshot: snapshot, maxRows: maxRows, progress: progress, checkCancellation: checkCancellation)
            } catch SnapshotError.restore {
                // The rest is decoded without the snapshot: what was scored with it is not kept (review Д5-2).
                progress?.results = []
                try checkCancellation()
            }
        }
        return try scoreAll(tokens, lines: lines, shared: shared, snapshot: nil, maxRows: maxRows, progress: progress, checkCancellation: checkCancellation)
    }

    private func scoreAll(_ tokens: [[llama_token]], lines: [String], shared: Int, snapshot: [UInt8]?, maxRows: Int? = nil, progress: ScoreProgress? = nil,
                          checkCancellation: () throws -> Void) throws -> [Double] {
        let skip = snapshot == nil ? 0 : shared - 1
        var results = [Double]()
        if let progress {
            // The same lines, tokenised the same: the decodes already done are not done again.
            if progress.lines != lines { (progress.lines, progress.results) = (lines, []) }
            results = progress.results
        }
        while results.count < tokens.count {
            try checkCancellation()
            var end = results.count
            var longest = 0, outputs = 0
            while end < tokens.count, end - results.count < min(Self.width, maxRows ?? Self.width) {
                longest = max(longest, tokens[end].count - 1)
                outputs += tokens[end].count - shared
                let size = end - results.count + 1
                if end > results.count && (longest * size > Self.capacity ||
                   (longest - skip) * size > Self.microbatch || outputs > Self.outputBudget) { break }
                end += 1
            }
            let rows = tokens[results.count..<end]
            results += try score(rows, start: shared, snapshot: snapshot, checkCancellation: checkCancellation)
            progress?.results = results
        }
        // No check here: a comparison that is finished is returned, not thrown away to be run again (T6.3, review Д3-2).
        return results
    }

    // Adapted from KeyType LlamaModelRuntime.swift (21df2cc1), captureSequenceState,
    // restore(_:intoSeq:) and decodeBranchGroup. No cache between calls.
    // Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
    private enum SnapshotError: Error { case restore }
    private func captureSequenceState(_ anchor: ArraySlice<llama_token>,
                                      _ checkCancellation: () throws -> Void) throws -> [UInt8]? {
        try checkCancellation()
        llama_memory_clear(llama_get_memory(context), false)
        guard let batch = llama_batch_ext_init(context) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        for (i, token) in anchor.enumerated() {
            let idx = llama_batch_ext_add_token(batch, 0, token)
            var position = Int32(i)
            guard idx >= 0, llama_batch_ext_set_pos(batch, idx, &position),
                  llama_batch_ext_set_output_logits(batch, idx, i == anchor.count - 1) else {
                throw InferenceError.evaluation
            }
        }
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
        try checkCancellation()
        let size = llama_state_seq_get_size(context, 0)
        guard size > 0, size <= 128 * 1024 * 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let written = buffer.withUnsafeMutableBufferPointer {
            llama_state_seq_get_data(context, $0.baseAddress, size, 0)
        }
        return written == size ? buffer : nil
    }

    private func restore(_ snapshot: [UInt8], intoSeq seqID: llama_seq_id) throws {
        let read = snapshot.withUnsafeBufferPointer {
            llama_state_seq_set_data(context, $0.baseAddress, snapshot.count, seqID)
        }
        guard read == snapshot.count else { throw SnapshotError.restore }
    }

    // KeyType CorrectionValidationScorer.swift, 21df2cc1. TokenID adapted to llama_token.
    // Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
    private static func commonTokenPrefix(_ sequences: [[llama_token]]) -> [llama_token] {
        guard var prefix = sequences.first else { return [] }
        for sequence in sequences.dropFirst() {
            let count = min(prefix.count, sequence.count)
            var index = 0
            while index < count, prefix[index] == sequence[index] {
                index += 1
            }
            if index < prefix.count {
                prefix.removeSubrange(index..<prefix.count)
            }
            if prefix.isEmpty { break }
        }
        return prefix
    }

    // Only the differing suffix contributes to log P(alternate) - log P(typed).
    private func score(_ rows: ArraySlice<[llama_token]>, start: Int, snapshot: [UInt8]?,
                       checkCancellation: () throws -> Void) throws -> [Double] {
        llama_memory_clear(llama_get_memory(context), false)
        guard let batch = llama_batch_ext_init(context) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        // Equal lengths let llama.cpp decode recurrent rows together. Repeating
        // the final token pads only the causal tail. Never score a padding token.
        let length = (rows.map(\.count).max() ?? 1) - 1
        // Each identical causal prefix needs only one distribution, even when
        // several candidates predict different next tokens from that prefix.
        var distributions = [ArraySlice<llama_token>: Int]()
        var outputs = [(index: Int32, predictions: [(row: Int, token: llama_token)])]()
        for (sequence, ids) in rows.enumerated() {
            if let snapshot {
                try checkCancellation()
                try restore(snapshot, intoSeq: llama_seq_id(sequence))
            }
            for i in (snapshot == nil ? 0 : start - 1)..<length {
                let token = ids[min(i, ids.count - 1)]
                let idx = llama_batch_ext_add_token(batch, Int32(sequence), token)
                var position = Int32(i)
                guard idx >= 0, llama_batch_ext_set_pos(batch, idx, &position) else {
                    throw InferenceError.evaluation
                }
                var output = false
                if i >= start - 1 && i < ids.count - 1 {
                    let prefix = ids[...i]
                    let target = (sequence, ids[i + 1])
                    if let slot = distributions[prefix] {
                        outputs[slot].predictions.append(target)
                    } else {
                        distributions[prefix] = outputs.count
                        outputs.append((idx, [target]))
                        output = true
                    }
                }
                guard llama_batch_ext_set_output_logits(batch, idx, output) else {
                    throw InferenceError.evaluation
                }
            }
        }
        try checkCancellation()
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
        let n = llama_vocab_n_tokens(vocab)
        guard n > 0 else { throw InferenceError.evaluation }
        let count = vDSP_Length(n)
        var scratch = [Float](repeating: 0, count: Int(n))
        var totals = Array(repeating: 0.0, count: rows.count)
        for (index, predictions) in outputs {
            try checkCancellation()
            guard let logits = llama_get_logits_ith(context, index) else {
                throw InferenceError.evaluation
            }
            var maximum: Float = 0
            vDSP_maxv(logits, 1, &maximum, count)
            guard maximum.isFinite else { throw InferenceError.evaluation }
            var shift = -maximum
            vDSP_vsadd(logits, 1, &shift, &scratch, 1, count)
            var vectorLength = n
            scratch.withUnsafeMutableBufferPointer { values in
                vvexpf(values.baseAddress!, values.baseAddress!, &vectorLength)
            }
            var sum = 0.0
            for value in scratch { sum += Double(value) }
            let normalizer = log(sum)
            for (row, token) in predictions {
                totals[row] += Double(logits[Int(token)] - maximum) - normalizer
            }
        }
        return totals
    }
}

// Key pipeline (G3). Additions only, kept in one block.
extension LocalModel {
    /// Decodes one token so that the first decision at a word boundary does not pay for loading
    /// weights onto the GPU and preparing kernels. As KeyType does when its mode is enabled.
    public func warmUp() throws {
        let tokens = try tokenize("\n")
        let memory = llama_get_memory(context)
        llama_memory_clear(memory, false)
        defer { llama_memory_clear(memory, true) }
        guard let batch = llama_batch_ext_init(context) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        var position: Int32 = 0
        let slot = llama_batch_ext_add_token(batch, 0, tokens[0])
        guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position),
              llama_batch_ext_set_output_logits(batch, slot, true),
              llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else { throw InferenceError.evaluation }
    }
}
