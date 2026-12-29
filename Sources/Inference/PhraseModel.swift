import Decisions
import Foundation
import llama

/// Decision 59: the model that writes a phrase out correctly (Gemma 4 E2B). One sequence, greedy. The start of the prompt is the same for
/// every phrase and stays in memory; only what differs from the request before is read again. Owned by one serial caller.
public final class PhraseModel {
    private static let capacity = 2048, microbatch = 512, longest = 160
    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    /// The tokens the memory holds.
    private var held: [llama_token] = []

    public init(url: URL) throws {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw InferenceError.load }
        LocalModel.startBackend()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 99
        guard let model = llama_model_load_from_file(url.path, modelParams) else { throw InferenceError.load }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(Self.capacity)
        params.n_seq_max = 1
        params.n_batch = params.n_ctx
        params.n_ubatch = UInt32(Self.microbatch)
        // The sliding window kept whole, so that the memory can be cut back to the common beginning.
        params.swa_full = true
        guard let vocab = llama_model_get_vocab(model), let context = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw InferenceError.load
        }
        (self.model, self.vocab, self.context) = (model, vocab, context)
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// What the model writes after `prompt`, up to the end of its turn or of the line.
    public func complete(_ prompt: String, checkCancellation: () throws -> Void = {}) throws -> String {
        try checkCancellation()
        let tokens = try tokenize(prompt)
        guard tokens.count + Self.longest <= Self.capacity else { throw InferenceError.tokenization }
        // At least the last token is read again: its answer is needed.
        var common = zip(tokens, held).prefix { $0 == $1 }.count
        common = min(common, tokens.count - 1)
        let memory = llama_get_memory(context)
        if !llama_memory_seq_rm(memory, 0, Int32(common), -1) {
            llama_memory_clear(memory, true)
            common = 0
        }
        held = Array(tokens[..<common])
        guard let batch = llama_batch_ext_init(context) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        func decode(_ part: ArraySlice<llama_token>) throws {
            llama_batch_ext_clear(batch)
            for (offset, id) in part.enumerated() {
                var position = Int32(held.count + offset)
                let slot = llama_batch_ext_add_token(batch, 0, id)
                guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position),
                      llama_batch_ext_set_output_logits(batch, slot, offset == part.count - 1) else { throw InferenceError.evaluation }
            }
            guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
                llama_memory_clear(memory, true)
                held = []
                throw InferenceError.evaluation
            }
            held += part
        }
        var rest = tokens[common...]
        while !rest.isEmpty {
            try checkCancellation()
            let part = rest.prefix(Self.microbatch)
            try decode(part)
            rest = rest.dropFirst(part.count)
        }
        let count = Int(llama_vocab_n_tokens(vocab))
        var bytes: [UInt8] = []
        for _ in 0..<Self.longest {
            try checkCancellation()
            guard let logits = llama_get_logits_ith(context, -1),
                  let id = TokenSampler.greedy(logits: UnsafeBufferPointer(start: logits, count: count)) else { throw InferenceError.evaluation }
            if llama_vocab_is_eog(vocab, id) || llama_vocab_is_control(vocab, id) { break }
            let piece = piece(id)
            if let end = piece.firstIndex(of: 10) { bytes += piece[..<end]; break }
            bytes += piece
            try decode([id][...])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func tokenize(_ text: String) throws -> [llama_token] {
        var ids = [llama_token](repeating: 0, count: Self.capacity)
        // With the model's own first token and the turn marks of the prompt.
        let count = llama_tokenize(vocab, text, Int32(text.utf8.count), &ids, Int32(ids.count), true, true)
        guard count > 0 else { throw InferenceError.tokenization }
        return Array(ids.prefix(Int(count)))
    }

    private func piece(_ id: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, id, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, id, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(Int(max(count, 0))).map(UInt8.init(bitPattern:))
    }
}
