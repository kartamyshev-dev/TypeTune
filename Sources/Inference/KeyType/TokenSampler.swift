// Adapted from KeyType, Packages/ConstrainedGeneration/Sources/ConstrainedGeneration/
// Sampling/TokenSampler.swift:60-138,141-185, revision 21df2cc1f5271d3712d567e3c2491ac09174caf3.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import Accelerate
import Foundation

/// A single split at the first token. The original, unmasked argmax stays
/// authoritative. Alternative roots use KeyType's admissible distribution.
package enum TokenSampler {
    // KeyType TokenSampler.swift:65-80. Keep the unmasked winner (including
    // stops) separate from the ranked alternatives. The model exposes a dense
    // row, so no per-token candidates or sampler state are needed for argmax.
    package static func greedy(logits: UnsafeBufferPointer<Float>) -> Int32? {
        guard let start = logits.baseAddress, !logits.isEmpty else { return nil }
        var maximum: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(start, 1, &maximum, &index, vDSP_Length(logits.count))
        return maximum.isFinite ? Int32(exactly: index) : nil
    }

    private struct TokenLogit {
        let tokenID: Int32
        let logit: Float
    }

    package static func rank(logits: UnsafeBufferPointer<Float>,
                             isAdmissible: (Int32) -> Bool) -> [Int32] {
        let candidates = topByLogit(logits, count: min(logits.count, 256))
        let scaled = candidates.filter { isAdmissible($0.tokenID) }
        guard let maxValue = scaled.map(\.logit).max() else { return [] }

        // Softmax over the admissible set, with temperature 1 and no bias.
        var expSum: Float = 0
        var exps = [Float](repeating: 0, count: scaled.count)
        for i in scaled.indices {
            let e = Foundation.exp(scaled[i].logit - maxValue)
            exps[i] = e
            expSum += e
        }
        guard expSum > 0 else { return [] }

        var ranked = scaled.indices.map { i in
            (tokenID: scaled[i].tokenID, probability: exps[i] / expSum)
        }
        ranked.sort { lhs, rhs in
            lhs.probability != rhs.probability
                ? lhs.probability > rhs.probability
                : lhs.tokenID < rhs.tokenID
        }
        let kept = ranked.prefix(3).prefix { $0.probability >= 0.02 }
        return (kept.isEmpty ? ranked.prefix(1) : kept).map(\.tokenID)
    }

    /// Returns the `count` highest-`logit` entries (in arbitrary order) using a bounded
    /// min-heap, so the full vocabulary is scanned once in O(n log count) without sorting it.
    private static func topByLogit(_ logits: UnsafeBufferPointer<Float>, count: Int) -> [TokenLogit] {
        var heap = [TokenLogit]()
        heap.reserveCapacity(count)

        func siftUp(_ start: Int) {
            var child = start
            while child > 0 {
                let parent = (child - 1) / 2
                if heap[child].logit < heap[parent].logit {
                    heap.swapAt(child, parent)
                    child = parent
                } else {
                    break
                }
            }
        }

        func siftDown(_ start: Int) {
            var parent = start
            let n = heap.count
            while true {
                let left = 2 * parent + 1
                let right = 2 * parent + 2
                var smallest = parent
                if left < n && heap[left].logit < heap[smallest].logit { smallest = left }
                if right < n && heap[right].logit < heap[smallest].logit { smallest = right }
                if smallest == parent { break }
                heap.swapAt(parent, smallest)
                parent = smallest
            }
        }

        for i in logits.indices where logits[i].isFinite {
            let logit = TokenLogit(tokenID: Int32(i), logit: logits[i])
            if heap.count < count {
                heap.append(logit)
                siftUp(heap.count - 1)
            } else if logit.logit > heap[0].logit {
                heap[0] = logit
                siftDown(0)
            }
        }
        return heap
    }
}
