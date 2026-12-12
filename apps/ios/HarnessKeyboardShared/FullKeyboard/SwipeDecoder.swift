// Adapted from anomalyco/hex (MIT, Copyright (c) 2026 Christopher Langton).

import CoreGraphics
import Foundation

/// SHARK2-inspired continuous gesture decoder mapping finger trajectories across the QWERTY
/// key plane into ranked word candidates in < 5 ms with minimal heap allocation.
nonisolated enum SwipeDecoder {
    struct Sample: Equatable, Sendable {
        let point: CGPoint
        let time: TimeInterval
    }

    struct Candidate: Equatable, Sendable {
        let word: String
        let score: Float
    }

    static let sampleCount = 32
    static let minimumGesturePitchLength: CGFloat = 0.62
    static let startRadiusPitches: CGFloat = 1.65
    static let endRadiusPitches: CGFloat = 2.25
    static let nearRadiusPitches: CGFloat = 1.95
    static let maxStartKeys = 4
    static let maxEndKeys = 8

    static func decode(
        samples: [Sample],
        keyCenters: [Character: CGPoint],
        pitch: CGSize,
        lexicon: SwipeLexicon = .shared,
        maxResults: Int = 3,
        personalOffsets: [Character: CGVector] = [:],
        preferredWords: Set<String> = [],
        bigramFollowers: [String] = []
    ) -> [Candidate] {
        guard samples.count >= 2, pitch.width > 1, pitch.height > 1 else { return [] }

        let pitchX = pitch.width
        let pitchY = pitch.height

        var pitchCenters: [Character: CGPoint] = [:]
        pitchCenters.reserveCapacity(keyCenters.count)
        let maxShiftX = pitchX * 0.25
        let maxShiftY = pitchY * 0.25
        for (ch, pt) in keyCenters {
            let offset = personalOffsets[ch] ?? .zero
            let clampedDx = min(maxShiftX, max(-maxShiftX, offset.dx * 0.5))
            let clampedDy = min(maxShiftY, max(-maxShiftY, offset.dy * 0.5))
            pitchCenters[ch] = CGPoint(x: (pt.x + clampedDx) / pitchX, y: (pt.y + clampedDy) / pitchY)
        }

        let gesturePitch: [Sample] = samples.map {
            Sample(point: CGPoint(x: $0.point.x / pitchX, y: $0.point.y / pitchY), time: $0.time)
        }

        let totalArcLength = arcLength(of: gesturePitch.map(\.point))
        guard totalArcLength >= minimumGesturePitchLength else { return [] }

        var gLoc = [CGPoint](repeating: .zero, count: sampleCount)
        resample(points: gesturePitch.map(\.point), into: &gLoc)

        var gShape = [CGPoint](repeating: .zero, count: sampleCount)
        normalizeShape(gLoc, into: &gShape)

        let repeatEvidence = detectRepeatKeys(samples: gesturePitch, pitchCenters: pitchCenters)

        let startPt = gLoc[0]
        let endPt = gLoc[sampleCount - 1]

        let sortedStarts: [(Character, CGFloat)] = pitchCenters
            .map { ($0.key, distSq($0.value, startPt)) }
            .sorted { $0.1 < $1.1 }
        let startThresholdSq = startRadiusPitches * startRadiusPitches
        let startKeys = Array(sortedStarts.prefix(maxStartKeys).filter { $0.1 <= startThresholdSq })
        let activeStarts = startKeys.isEmpty ? Array(sortedStarts.prefix(1)) : startKeys
        var startDistMap: [Character: CGFloat] = [:]
        for (ch, d2) in activeStarts { startDistMap[ch] = d2 }

        let sortedEnds: [(Character, CGFloat)] = pitchCenters
            .map { ($0.key, distSq($0.value, endPt)) }
            .sorted { $0.1 < $1.1 }
        let endThresholdSq = endRadiusPitches * endRadiusPitches
        let filteredEnds = sortedEnds.prefix(maxEndKeys).filter { $0.1 <= endThresholdSq }
        let activeEnds = filteredEnds.isEmpty ? Array(sortedEnds.prefix(2)) : Array(filteredEnds)
        var endDistMap: [Character: CGFloat] = [:]
        for (ch, d2) in activeEnds { endDistMap[ch] = d2 }

        // Precompute min squared distance from each alphabet key to the resampled gesture path.
        let nearThresholdSq = nearRadiusPitches * nearRadiusPitches
        var validKeys: Set<Character> = []
        validKeys.reserveCapacity(26)
        for (ch, kc) in pitchCenters {
            var best = CGFloat.greatestFiniteMagnitude
            for gp in gLoc {
                let d2 = distSq(kc, gp)
                if d2 < best { best = d2 }
            }
            if best <= nearThresholdSq {
                validKeys.insert(ch)
            }
        }

        var tmplLoc = [CGPoint](repeating: .zero, count: sampleCount)
        var tmplShape = [CGPoint](repeating: .zero, count: sampleCount)
        var templatePoints: [CGPoint] = []
        templatePoints.reserveCapacity(24)

        var shortlist: [(entry: SwipeLexicon.Entry, coarseScore: Float, shapeDist: Float, repeatAdj: Float, endpointPenalty: Float)] = []
        shortlist.reserveCapacity(128)

        let minIdeal = max(0.30, totalArcLength * 0.30)
        let maxIdeal = max(1.2, totalArcLength * 2.15)

        for (firstCh, startD2) in activeStarts {
            let bucket = lexicon.entries(startingWith: firstCh)
            for entry in bucket {
                guard entry.letters.count >= 2 else { continue }
                guard let lastCh = entry.uniqueConsecutive.last,
                      let endD2 = endDistMap[lastCh] else { continue }
                guard entry.letterSet.isSubset(of: validKeys) else { continue }

                templatePoints.removeAll(keepingCapacity: true)
                var missingKey = false
                for ch in entry.uniqueConsecutive {
                    guard let pt = pitchCenters[ch] else { missingKey = true; break }
                    templatePoints.append(pt)
                }
                if missingKey || templatePoints.isEmpty { continue }

                if templatePoints.count >= 2 {
                    let idealLen = arcLength(of: templatePoints)
                    guard idealLen >= minIdeal, idealLen <= maxIdeal else { continue }
                }

                resample(points: templatePoints, into: &tmplLoc)
                normalizeShape(tmplLoc, into: &tmplShape)

                var locSum: CGFloat = 0
                var shapeSum: CGFloat = 0
                for i in 0..<sampleCount {
                    locSum += distSq(gLoc[i], tmplLoc[i])
                    shapeSum += distSq(gShape[i], tmplShape[i])
                }
                let locMean = Float(locSum / CGFloat(sampleCount))
                let shapeMean = Float(shapeSum / CGFloat(sampleCount))
                let epPenalty = Float(startD2 * 5.2 + endD2 * 4.5)

                var repeatAdj: Float = 0
                if !entry.repeatChars.isEmpty {
                    let hit = entry.repeatChars.contains { repeatEvidence.contains($0) }
                    repeatAdj = hit ? -4.5 : 0.32
                }

                let coarse = locMean * 26.0 + shapeMean * 42.0 + epPenalty + entry.freqCost * 0.9 + repeatAdj
                shortlist.append((entry, coarse, shapeMean, repeatAdj, epPenalty))
            }
        }

        guard !shortlist.isEmpty else { return [] }
        shortlist.sort { $0.coarseScore < $1.coarseScore }
        let topShortlist = shortlist.prefix(48)

        var bigramBonusByWord: [String: Float] = [:]
        for (idx, word) in bigramFollowers.prefix(3).enumerated() {
            let bonus: Float = idx == 0 ? -1.35 : (idx == 1 ? -0.95 : -0.65)
            let key = word.lowercased()
            if bigramBonusByWord[key] == nil {
                bigramBonusByWord[key] = bonus
            }
        }

        var refined: [Candidate] = []
        refined.reserveCapacity(topShortlist.count)

        for item in topShortlist {
            templatePoints.removeAll(keepingCapacity: true)
            for ch in item.entry.uniqueConsecutive {
                if let pt = pitchCenters[ch] {
                    templatePoints.append(pt)
                }
            }
            resample(points: templatePoints, into: &tmplLoc)

            var directLocSum: CGFloat = 0
            for i in 0..<sampleCount {
                directLocSum += distSq(gLoc[i], tmplLoc[i])
            }
            let directLoc = Float(directLocSum / CGFloat(sampleCount))
            let dtwLoc = bandedDTW(gLoc, tmplLoc, band: 4)
            let blendedLoc = 0.65 * dtwLoc + 0.35 * directLoc

            let personalBonus: Float = preferredWords.contains(item.entry.word) ? -0.65 : 0.0
            let bigramBonus: Float = bigramBonusByWord[item.entry.word] ?? 0.0

            let finalScore = blendedLoc * 28.0
                + item.shapeDist * 44.0
                + item.endpointPenalty
                + item.entry.freqCost * 0.9
                + item.repeatAdj
                + personalBonus
                + bigramBonus

            refined.append(Candidate(word: item.entry.word, score: finalScore))
        }

        refined.sort { $0.score < $1.score }
        return Array(refined.prefix(maxResults))
    }

    // MARK: - Geometry & DTW Helpers

    private static func distSq(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return dx * dx + dy * dy
    }

    private static func arcLength(of points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else { return 0 }
        var total: CGFloat = 0
        for i in 1..<points.count {
            total += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        return total
    }

    private static func resample(points: [CGPoint], into out: inout [CGPoint]) {
        guard !points.isEmpty else { return }
        if points.count == 1 {
            for i in 0..<sampleCount { out[i] = points[0] }
            return
        }
        let total = arcLength(of: points)
        guard total > 1e-5 else {
            for i in 0..<sampleCount { out[i] = points[0] }
            return
        }

        let step = total / CGFloat(sampleCount - 1)
        out[0] = points[0]
        var segIndex = 0
        var accumulated: CGFloat = 0
        var prev = points[0]

        for k in 1..<(sampleCount - 1) {
            let target = CGFloat(k) * step
            while segIndex + 1 < points.count {
                let next = points[segIndex + 1]
                let segLen = hypot(next.x - prev.x, next.y - prev.y)
                if accumulated + segLen >= target, segLen > 1e-6 {
                    let t = (target - accumulated) / segLen
                    let p = CGPoint(x: prev.x + (next.x - prev.x) * t, y: prev.y + (next.y - prev.y) * t)
                    out[k] = p
                    prev = p
                    accumulated = target
                    break
                } else {
                    accumulated += segLen
                    segIndex += 1
                    prev = next
                }
            }
            if segIndex + 1 >= points.count {
                out[k] = points[points.count - 1]
            }
        }
        out[sampleCount - 1] = points[points.count - 1]
    }

    private static func normalizeShape(_ points: [CGPoint], into out: inout [CGPoint]) {
        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        for p in points {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let cx = (minX + maxX) * 0.5
        let cy = (minY + maxY) * 0.5
        let scale = max(maxX - minX, maxY - minY, 0.55)
        for i in 0..<sampleCount {
            out[i] = CGPoint(x: (points[i].x - cx) / scale, y: (points[i].y - cy) / scale)
        }
    }

    private static func bandedDTW(_ a: [CGPoint], _ b: [CGPoint], band: Int) -> Float {
        let n = sampleCount
        let inf = CGFloat.greatestFiniteMagnitude
        var prevRow = [CGFloat](repeating: inf, count: n)
        var currRow = [CGFloat](repeating: inf, count: n)
        prevRow[0] = distSq(a[0], b[0])
        for j in 1...min(band, n - 1) {
            prevRow[j] = prevRow[j - 1] + distSq(a[0], b[j])
        }

        for i in 1..<n {
            for j in 0..<n { currRow[j] = inf }
            let jStart = max(0, i - band)
            let jEnd = min(n - 1, i + band)
            for j in jStart...jEnd {
                var best = prevRow[j]
                if j > jStart && currRow[j - 1] < best { best = currRow[j - 1] }
                if j > 0 && prevRow[j - 1] < best { best = prevRow[j - 1] }
                currRow[j] = distSq(a[i], b[j]) + best
            }
            swap(&prevRow, &currRow)
        }
        return Float(prevRow[n - 1] / CGFloat(n))
    }

    /// Detects double-letter evidence when the finger dwells on a key center (`>= 105 ms`
    /// inside 0.36 pitches) or loops back over a key center inside a tiny radius.
    private static func detectRepeatKeys(
        samples: [Sample],
        pitchCenters: [Character: CGPoint]
    ) -> Set<Character> {
        var hits: Set<Character> = []
        guard samples.count >= 3 else { return hits }

        // 1. Dwell check across contiguous slow clusters (tighter at endpoints so normal lift pause doesn't trigger).
        var anchorIdx = 0
        while anchorIdx < samples.count {
            let anchor = samples[anchorIdx]
            let atBoundary = anchorIdx == 0
            var endIdx = anchorIdx + 1
            let radius: CGFloat = atBoundary ? 0.16 : 0.34
            while endIdx < samples.count {
                let d = hypot(samples[endIdx].point.x - anchor.point.x, samples[endIdx].point.y - anchor.point.y)
                if d > radius { break }
                endIdx += 1
            }
            let touchesEnd = endIdx == samples.count
            let effectiveRadius: CGFloat = touchesEnd ? 0.16 : radius
            var maxDev: CGFloat = 0
            for idx in anchorIdx..<endIdx {
                maxDev = max(maxDev, hypot(samples[idx].point.x - anchor.point.x, samples[idx].point.y - anchor.point.y))
            }
            let minDuration: TimeInterval = (atBoundary || touchesEnd) ? 0.14 : 0.105
            let dwell = samples[endIdx - 1].time - anchor.time
            if dwell >= minDuration && endIdx - anchorIdx >= 2 && maxDev <= effectiveRadius {
                if let nearest = nearestKey(to: anchor.point, in: pitchCenters, maxDist: 0.65) {
                    hits.insert(nearest)
                }
            }
            anchorIdx = max(anchorIdx + 1, endIdx)
        }

        // 2. Angular direction reversal loop check in the middle of the path
        if samples.count >= 5 {
            for i in 1..<(samples.count - 1) {
                let v1 = CGVector(dx: samples[i].point.x - samples[i - 1].point.x, dy: samples[i].point.y - samples[i - 1].point.y)
                let v2 = CGVector(dx: samples[i + 1].point.x - samples[i].point.x, dy: samples[i + 1].point.y - samples[i].point.y)
                let l1 = hypot(v1.dx, v1.dy)
                let l2 = hypot(v2.dx, v2.dy)
                guard l1 > 0.04, l2 > 0.04 else { continue }
                let cosTheta = (v1.dx * v2.dx + v1.dy * v2.dy) / (l1 * l2)
                if cosTheta < -0.78 {
                    if let nearest = nearestKey(to: samples[i].point, in: pitchCenters, maxDist: 0.6) {
                        hits.insert(nearest)
                    }
                }
            }
        }
        return hits
    }

    private static func nearestKey(
        to point: CGPoint,
        in pitchCenters: [Character: CGPoint],
        maxDist: CGFloat
    ) -> Character? {
        var bestChar: Character?
        var bestSq = maxDist * maxDist
        for (ch, pt) in pitchCenters {
            let d2 = distSq(point, pt)
            if d2 <= bestSq {
                bestSq = d2
                bestChar = ch
            }
        }
        return bestChar
    }
}
