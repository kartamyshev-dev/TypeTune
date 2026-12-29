import Decisions
import Foundation
import llama

/// Decision 66: a model that marks after every word which sign follows (RUPunct, a BERT with a layer of marks on top). It runs on the processor: Gemma and the layout model
/// keep the graphics to themselves. Owned by one serial caller.
public final class CommaModel {
    private static let capacity = 512
    private let model: OpaquePointer, context: OpaquePointer
    private let pieces: WordPiece
    /// The layer of marks: one row a label, and the sign each means.
    private let weights: [Float], bias: [Float], width: Int, signs: [OwnCommas.Mark?]

    /// - folder: `model.gguf`, `vocab.txt`, `head.bin` (rows, columns, weights, bias), `labels.txt`.
    public init(folder: URL) throws {
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        guard let pieces = (try? String(contentsOf: file("vocab.txt"), encoding: .utf8)).flatMap(WordPiece.init(vocabulary:)),
              let labels = try? String(contentsOf: file("labels.txt"), encoding: .utf8).split(separator: "\n"),
              let head = try? Data(contentsOf: file("head.bin")), head.count > 8 else { throw InferenceError.load }
        let sizes = head.prefix(8).withUnsafeBytes { [Int($0.loadUnaligned(as: UInt32.self)), Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))] }
        guard sizes[0] == labels.count, sizes[1] > 0, head.count == 8 + (sizes[0] * sizes[1] + sizes[0]) * 4 else { throw InferenceError.load }
        let numbers = head.dropFirst(8).withUnsafeBytes { raw in (0..<raw.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        LocalModel.startBackend()
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 0
        guard let model = llama_model_load_from_file(file("model.gguf").path, modelParams) else { throw InferenceError.load }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(Self.capacity)
        params.n_batch = params.n_ctx
        params.n_ubatch = params.n_ctx
        params.n_seq_max = 1
        params.embeddings = true
        params.pooling_type = LLAMA_POOLING_TYPE_NONE
        params.op_offload = false
        params.offload_kqv = false
        params.n_threads = 4
        params.n_threads_batch = 4
        guard Int(llama_model_n_embd(model)) == sizes[1], let context = llama_init_from_model(model, params) else {
            llama_model_free(model)
            throw InferenceError.load
        }
        (self.model, self.context, self.pieces, width) = (model, context, pieces, sizes[1])
        weights = Array(numbers[..<(sizes[0] * sizes[1])])
        bias = Array(numbers[(sizes[0] * sizes[1])...])
        signs = labels.map { OwnCommas.Mark(label: String($0)) }
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// For every word, how likely each sign stands after it. Of no meaning for the last one, which ends the text.
    public func odds(_ words: [String]) throws -> [OwnCommas.Mark: [Double]] {
        var tokens = [pieces.begin], starts: [Int] = []
        for word in words {
            starts.append(tokens.count)
            let own = pieces.pieces(word)
            tokens += own.isEmpty ? pieces.pieces("-") : own
        }
        tokens.append(pieces.end)
        guard tokens.count <= Self.capacity else { throw InferenceError.tokenization }
        guard let batch = llama_batch_ext_init(context) else { throw InferenceError.evaluation }
        defer { llama_batch_ext_free(batch) }
        for (place, token) in tokens.enumerated() {
            var position = Int32(place)
            let slot = llama_batch_ext_add_token(batch, 0, token)
            guard slot >= 0, llama_batch_ext_set_pos(batch, slot, &position), llama_batch_ext_set_output_embd(batch, slot, true) else { throw InferenceError.evaluation }
        }
        guard llama_process(context, LLAMA_PROCESS_TYPE_ENCODE, batch) == 0 else { throw InferenceError.evaluation }
        var result: [OwnCommas.Mark: [Double]] = [:]
        for start in starts {
            guard let state = llama_get_embeddings_ith(context, Int32(start)) else { throw InferenceError.evaluation }
            let marks = bias.indices.map { row -> Double in
                var sum = bias[row]
                for column in 0..<width { sum += weights[row * width + column] * state[column] }
                return Double(sum)
            }
            let top = marks.max()!, odds = marks.map { exp($0 - top) }, all = odds.reduce(0, +)
            for sign in OwnCommas.Mark.allCases { result[sign, default: []].append(zip(odds, signs).reduce(0) { $1.1 == sign ? $0 + $1.0 : $0 } / all) }
        }
        return result
    }
}
