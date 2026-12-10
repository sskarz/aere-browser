//
//  TidyClustering.swift
//  Aere Browser
//
//  (M16b quality round 2) Groups tabs by embedding similarity, in code: agglomerative clustering with average linkage
//  over cosine similarity of mean-centred vectors (centring removes what every title has in common, which the mean-pooled
//  contextual vectors are dominated by). Pure and nonisolated; cost is O(n^2) similarities and O(n^3) merges worst case,
//  fine for the 400-tab cap (a few ms).
//

import Foundation
import Accelerate

nonisolated enum TidyClustering {
    /// Unit vectors with the mean of the set removed, re-normalized.
    static func centered(_ vectors: [[Float]]) -> [[Float]] {
        guard let first = vectors.first, vectors.count > 1 else { return vectors }
        var mean = [Float](repeating: 0, count: first.count)
        for vector in vectors where vector.count == mean.count { for i in 0..<mean.count { mean[i] += vector[i] } }
        let n = Float(vectors.count)
        for i in 0..<mean.count { mean[i] /= n }
        return vectors.map { vector in
            guard vector.count == mean.count else { return vector }
            return VectorMath.normalized(zip(vector, mean).map { $0 - $1 })
        }
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    /// Clusters of indices (each at least `minimumSize`), in order of first member. `vectors` should be unit length.
    /// Average linkage; merging stops when the best cluster pair's average similarity falls below `threshold`.
    static func cluster(_ vectors: [[Float]], threshold: Float, minimumSize: Int = 2, maximumSize: Int = Int.max) -> [[Int]] {
        let n = vectors.count
        guard n > 1 else { return [] }
        var sim = [[Float]](repeating: [Float](repeating: 0, count: n), count: n)
        for i in 0..<n { for j in (i + 1)..<n { let s = similarity(vectors[i], vectors[j]); sim[i][j] = s; sim[j][i] = s } }
        var members: [[Int]] = (0..<n).map { [$0] }
        var alive = Array(repeating: true, count: n)
        // Average similarity between live clusters, kept as sums.
        var sum = sim
        while true {
            var best: Float = -.infinity
            var pair = (0, 0)
            for i in 0..<n where alive[i] {
                for j in (i + 1)..<n where alive[j] && members[i].count + members[j].count <= maximumSize {
                    let average = sum[i][j] / Float(members[i].count * members[j].count)
                    if average > best { best = average; pair = (i, j) }
                }
            }
            guard best >= threshold, best > -.infinity else { break }
            let (i, j) = pair
            members[i] += members[j]
            alive[j] = false
            for k in 0..<n where alive[k] && k != i {
                sum[i][k] += sum[j][k]
                sum[k][i] = sum[i][k]
            }
        }
        return (0..<n).filter { alive[$0] && members[$0].count >= minimumSize }
            .map { members[$0].sorted() }
            .sorted { $0[0] < $1[0] }
    }

    /// The text embedded for a tab.
    static func text(for tab: TidyTab) -> String {
        tab.host.isEmpty ? tab.title : "\(tab.title) \u{2014} \(tab.host)"
    }
}
