import Foundation

struct CustomPKCurvePoint: Codable, Equatable, Hashable, Sendable {
    var hour: Double
    var level: Double
}

struct CustomPKCurve: Codable, Equatable, Hashable, Sendable {
    var points: [CustomPKCurvePoint]
    var summary: String?
    var sourceExcerpt: String?
    var estimatedTmaxHours: Double?
    var estimatedHalflifeHours: Double?
    var generatedAt: Date?

    var isValid: Bool {
        normalized() != nil
    }

    var durationHours: Double {
        points.map(\.hour).max() ?? 0
    }

    func normalized() -> CustomPKCurve? {
        let valid = points.filter {
            $0.hour.isFinite && $0.hour >= 0 && $0.level.isFinite && $0.level >= 0
        }
        guard valid.count >= 2 else { return nil }
        var byHour: [Double: Double] = [:]
        for pt in valid {
            let roundedHour = (pt.hour * 1000).rounded() / 1000
            byHour[roundedHour] = max(byHour[roundedHour] ?? 0, pt.level)
        }
        var sorted = byHour.keys.sorted().map { CustomPKCurvePoint(hour: $0, level: byHour[$0] ?? 0) }
        guard let maxLevel = sorted.map(\.level).max(), maxLevel > 0 else { return nil }
        if let first = sorted.first, first.hour > 0 {
            sorted.insert(CustomPKCurvePoint(hour: 0, level: 0), at: 0)
        }
        guard sorted.count >= 2 else { return nil }
        let scaled = sorted.map {
            CustomPKCurvePoint(hour: $0.hour, level: ($0.level / maxLevel) * 100.0)
        }
        return CustomPKCurve(
            points: scaled,
            summary: summary?.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceExcerpt: sourceExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines),
            estimatedTmaxHours: estimatedTmaxHours.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            estimatedHalflifeHours: estimatedHalflifeHours.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
            generatedAt: generatedAt
        )
    }

    /// Evaluates the normalized single-dose curve (peak = 100) using Fritsch–Carlson monotone cubic interpolation
    /// so the curve stays smooth without overshoot or negative dips.
    func evaluate(at time: Double) -> Double {
        guard time.isFinite, time >= 0, points.count >= 2 else { return 0 }
        let n = points.count
        if time <= points[0].hour { return max(0, points[0].level) }
        if time >= points[n - 1].hour {
            let last = points[n - 1]
            guard last.level > 0.05 else { return 0 }
            let dt = time - last.hour
            let k: Double
            if let hl = estimatedHalflifeHours, hl.isFinite, hl > 0 {
                k = log(2) / hl
            } else if n >= 2, points[n - 2].level > last.level, last.hour > points[n - 2].hour {
                k = log(points[n - 2].level / last.level) / (last.hour - points[n - 2].hour)
            } else {
                k = log(2) / max(last.hour * 0.25, 1.0)
            }
            let value = last.level * exp(-k * dt)
            return value.isFinite && value >= 1e-4 ? value : 0
        }

        // Binary search for segment [i, i + 1]
        var lo = 0
        var hi = n - 2
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if points[mid].hour <= time { lo = mid } else { hi = mid - 1 }
        }
        let i = lo
        let x0 = points[i].hour
        let x1 = points[i + 1].hour
        let h = x1 - x0
        guard h > 0 else { return points[i].level }

        let y0 = points[i].level
        let y1 = points[i + 1].level
        let d = (y1 - y0) / h

        func slopeAt(_ idx: Int) -> Double {
            if idx == 0 {
                let h0 = points[1].hour - points[0].hour
                return h0 > 0 ? (points[1].level - points[0].level) / h0 : 0
            }
            if idx == n - 1 {
                let hl = points[n - 1].hour - points[n - 2].hour
                return hl > 0 ? (points[n - 1].level - points[n - 2].level) / hl : 0
            }
            let hPrev = points[idx].hour - points[idx - 1].hour
            let hNext = points[idx + 1].hour - points[idx].hour
            guard hPrev > 0, hNext > 0 else { return 0 }
            let dPrev = (points[idx].level - points[idx - 1].level) / hPrev
            let dNext = (points[idx + 1].level - points[idx].level) / hNext
            if dPrev == 0 || dNext == 0 || (dPrev > 0) != (dNext > 0) { return 0 }
            let w1 = 2 * hNext + hPrev
            let w2 = hNext + 2 * hPrev
            return (w1 + w2) / (w1 / dPrev + w2 / dNext)
        }

        var m0 = slopeAt(i)
        var m1 = slopeAt(i + 1)
        if abs(d) < 1e-12 {
            m0 = 0; m1 = 0
        } else {
            let a = m0 / d
            let b = m1 / d
            let mag = a * a + b * b
            if mag > 9.0 {
                let tau = 3.0 / sqrt(mag)
                m0 = tau * a * d
                m1 = tau * b * d
            }
        }

        let t = (time - x0) / h
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        let value = h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1
        return value.isFinite ? max(0, value) : 0
    }

    static func decode(from json: String?) -> CustomPKCurve? {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(CustomPKCurve.self, from: data))?.normalized()
    }

    func encodedJSON() -> String? {
        guard let clean = normalized() else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(clean) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct DoseAmount: Equatable {
    let value: Double
    let unit: String

    static func parse(_ text: String) -> DoseAmount? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "半", with: "0.5")
            .replacingOccurrences(of: "每次", with: "")
            .replacingOccurrences(of: "一次", with: "")
            .replacingOccurrences(of: "每日", with: "")
            .replacingOccurrences(of: "每天", with: "")
            .replacingOccurrences(of: "一日", with: "")
            .replacingOccurrences(of: "一天", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip common Chinese/English frequency suffixes like "/次", "/日", "/天", "/剂"
        for suffix in ["/次", "／次", "/日", "／日", "/天", "／天", "/剂", "／剂", "每回", "每顿"] {
            if cleaned.hasSuffix(suffix) {
                cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        let pattern = #"^([0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:\s*/\s*([0-9]+(?:\.[0-9]+)?))?\s*(mg|g|μg|µg|ug|mcg|毫克|克|微克|ml|毫升|片|粒|颗|袋|滴|喷|吸|支|包|丸)?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)) else { return nil }
        func part(_ index: Int) -> String {
            guard let range = Range(match.range(at: index), in: cleaned) else { return "" }
            return String(cleaned[range])
        }
        guard let numerator = Double(part(1)) else { return nil }
        let denominator = part(2).isEmpty ? 1 : Double(part(2)) ?? 0
        guard denominator > 0 else { return nil }
        let unit = part(3)
        let scale: Double
        let canonical: String
        switch unit {
        case "g", "克": scale = 1000; canonical = "mg"
        case "μg", "µg", "ug", "mcg", "微克": scale = 0.001; canonical = "mg"
        case "mg", "毫克": scale = 1; canonical = "mg"
        case "ml", "毫升": scale = 1; canonical = "ml"
        case "颗", "粒": scale = 1; canonical = "粒"
        default: scale = 1; canonical = unit
        }
        let value = numerator / denominator * scale
        guard value.isFinite, value > 0 else { return nil }
        return DoseAmount(value: value, unit: canonical)
    }
}

enum ConcentrationModel {
    struct Dose {
        let hour: Double
        let amount: DoseAmount
    }

    struct Curve {
        let points: [(hour: Double, level: Double)]
        let count: Int
        let excluded: Int
        let incompatibleUnits: Bool
    }

    static func curve(doses: [Dose], halfLife: Double, tmax: Double, windowHours: Double = 24) -> Curve {
        let clamped = min(max(windowHours.isFinite ? windowHours : 24, 1), 720)
        return curve(doses: doses, halfLife: halfLife, tmax: tmax, startHour: -clamped, endHour: clamped)
    }

    static func curve(doses: [Dose], halfLife: Double, tmax: Double, startHour: Double, endHour: Double) -> Curve {
        guard halfLife.isFinite, halfLife > 0, tmax.isFinite, tmax > 0,
              startHour.isFinite, endHour.isFinite, endHour > startHour else {
            return Curve(points: [], count: 0, excluded: doses.count, incompatibleUnits: false)
        }
        let span = min(max(endHour - startHour, 1), 1440)
        let clampedStart = startHour
        let clampedEnd = startHour + span
        let elimination = log(2) / halfLife
        let absorption = absorptionRate(elimination: elimination, tmax: tmax)
        let peak = profile(time: tmax, elimination: elimination, absorption: absorption)
        guard peak.isFinite, peak > 0 else { return Curve(points: [], count: 0, excluded: 0, incompatibleUnits: false) }
        // Retain doses contributing at least one millionth of their own peak in this window.
        let relevant = doses.filter { dose in
            guard dose.hour.isFinite, dose.amount.value.isFinite, dose.amount.value > 0,
                  dose.hour <= clampedEnd else { return false }
            let left = max(0, clampedStart - dose.hour)
            let right = clampedEnd - dose.hour
            guard right >= left else { return false }
            let candidates = [left, right, min(right, max(left, tmax))]
            let visibility = candidates.map { profile(time: $0, elimination: elimination, absorption: absorption) / peak }.max() ?? 0
            return visibility.isFinite && visibility >= 1e-6
        }
        let excluded = doses.count - relevant.count
        guard Set(relevant.map { $0.amount.unit }).count <= 1 else {
            return Curve(points: [], count: relevant.count, excluded: excluded, incompatibleUnits: true)
        }
        guard !relevant.isEmpty else { return Curve(points: [], count: 0, excluded: excluded, incompatibleUnits: false) }
        let gridStep: Double = span <= 96 ? 0.25 : (span <= 336 ? 0.5 : 1.0)
        let stepCount = max(1, Int((span / gridStep).rounded(.up)))
        var hours = Set((0...stepCount).map { min(clampedEnd, clampedStart + Double($0) * gridStep) })
        hours.insert(clampedStart)
        hours.insert(clampedEnd)
        if clampedStart <= 0 && clampedEnd >= 0 { hours.insert(0) }
        for dose in relevant {
            // Sample the rise and decay around every dose, including the exact peak.
            let scale = min(tmax, 1 / min(elimination, absorption))
            for index in 0...32 {
                let hour = dose.hour + tmax * Double(index) / 32
                if (clampedStart...clampedEnd).contains(hour) { hours.insert(hour) }
            }
            var delta = scale / 16
            for _ in 0..<256 {
                let hour = dose.hour + tmax + delta
                if hour > clampedEnd { break }
                if hour >= clampedStart { hours.insert(hour) }
                delta *= 1.25
            }
        }
        let points = hours.sorted().map { hour in
            let level = relevant.reduce(0.0) { total, dose in
                total + dose.amount.value * 100 * profile(time: hour - dose.hour, elimination: elimination, absorption: absorption) / peak
            }
            return (hour: hour, level: max(0, level))
        }
        return Curve(points: points, count: relevant.count, excluded: excluded, incompatibleUnits: false)
    }

    static func curve(doses: [Dose], customCurve: CustomPKCurve, startHour: Double, endHour: Double) -> Curve {
        guard let normalized = customCurve.normalized(),
              startHour.isFinite, endHour.isFinite, endHour > startHour else {
            return Curve(points: [], count: 0, excluded: doses.count, incompatibleUnits: false)
        }
        let span = min(max(endHour - startHour, 1), 1440)
        let clampedStart = startHour
        let clampedEnd = startHour + span
        let curvePoints = normalized.points
        let maxCurveHour = curvePoints.last?.hour ?? 0
        let tailWindow: Double
        if let last = curvePoints.last, last.level > 0.05 {
            let hl = normalized.estimatedHalflifeHours ?? max(maxCurveHour * 0.25, 1.0)
            tailWindow = hl * 20
        } else {
            tailWindow = 0
        }
        let effectiveMaxAge = maxCurveHour + tailWindow

        let relevant = doses.filter { dose in
            guard dose.hour.isFinite, dose.amount.value.isFinite, dose.amount.value > 0,
                  dose.hour <= clampedEnd else { return false }
            let left = max(0, clampedStart - dose.hour)
            let right = clampedEnd - dose.hour
            guard right >= left, left <= effectiveMaxAge else { return false }
            var maxVal = max(normalized.evaluate(at: left), normalized.evaluate(at: right))
            for pt in curvePoints where pt.hour >= left && pt.hour <= right {
                maxVal = max(maxVal, pt.level)
            }
            return maxVal.isFinite && (maxVal / 100.0) >= 1e-6
        }
        let excluded = doses.count - relevant.count
        guard Set(relevant.map { $0.amount.unit }).count <= 1 else {
            return Curve(points: [], count: relevant.count, excluded: excluded, incompatibleUnits: true)
        }
        guard !relevant.isEmpty else {
            return Curve(points: [], count: 0, excluded: excluded, incompatibleUnits: false)
        }

        let gridStep: Double = span <= 96 ? 0.25 : (span <= 336 ? 0.5 : 1.0)
        let stepCount = max(1, Int((span / gridStep).rounded(.up)))
        var hours = Set((0...stepCount).map { min(clampedEnd, clampedStart + Double($0) * gridStep) })
        hours.insert(clampedStart)
        hours.insert(clampedEnd)
        if clampedStart <= 0 && clampedEnd >= 0 { hours.insert(0) }

        for dose in relevant {
            for idx in curvePoints.indices {
                let h = dose.hour + curvePoints[idx].hour
                if (clampedStart...clampedEnd).contains(h) { hours.insert(h) }
                if idx + 1 < curvePoints.count {
                    let mid = dose.hour + (curvePoints[idx].hour + curvePoints[idx + 1].hour) / 2
                    if (clampedStart...clampedEnd).contains(mid) { hours.insert(mid) }
                }
            }
        }

        let points = hours.sorted().map { hour in
            let level = relevant.reduce(0.0) { total, dose in
                let age = hour - dose.hour
                guard age >= 0 else { return total }
                return total + dose.amount.value * normalized.evaluate(at: age)
            }
            return (hour: hour, level: max(0, level))
        }
        return Curve(points: points, count: relevant.count, excluded: excluded, incompatibleUnits: false)
    }

    // Solve in log(ka / ke) space, including absorption slower than elimination.
    static func absorptionRate(elimination: Double, tmax: Double) -> Double {
        let target = elimination * tmax
        func ratio(_ x: Double) -> Double {
            if abs(x) < 1e-7 { return 1 - x / 2 + x * x / 12 }
            return x / expm1(x)
        }
        var low = -max(64, target * 2)
        var high = 64.0
        for _ in 0..<160 {
            let middle = (low + high) / 2
            if ratio(middle) > target { low = middle } else { high = middle }
        }
        return elimination * exp((low + high) / 2)
    }

    static func profile(time: Double, elimination: Double, absorption: Double) -> Double {
        guard time > 0 else { return 0 }
        let difference = abs(absorption - elimination)
        if difference < elimination * 1e-7 { return time * exp(-elimination * time) }
        return exp(-min(elimination, absorption) * time) * -expm1(-difference * time) / difference
    }
}
