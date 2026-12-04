import Foundation

struct DoseAmount: Equatable {
    let value: Double
    let unit: String

    static func parse(_ text: String) -> DoseAmount? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "半", with: "0.5")
        let pattern = #"^([0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:\s*/\s*([0-9]+(?:\.[0-9]+)?))?\s*(mg|g|μg|µg|ug|mcg|毫克|克|微克|ml|毫升|片|粒|颗|袋|滴)?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func part(_ index: Int) -> String {
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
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
        guard halfLife.isFinite, halfLife > 0, tmax.isFinite, tmax > 0 else {
            return Curve(points: [], count: 0, excluded: doses.count, incompatibleUnits: false)
        }
        let windowHours = min(max(windowHours.isFinite ? windowHours : 24, 1), 168)
        let elimination = log(2) / halfLife
        let absorption = absorptionRate(elimination: elimination, tmax: tmax)
        let peak = profile(time: tmax, elimination: elimination, absorption: absorption)
        guard peak.isFinite, peak > 0 else { return Curve(points: [], count: 0, excluded: 0, incompatibleUnits: false) }
        // Retain doses contributing at least one millionth of their own peak in this window.
        let relevant = doses.filter { dose in
            guard dose.hour.isFinite, dose.amount.value.isFinite, dose.amount.value > 0,
                  dose.hour <= windowHours, dose.hour + tmax >= -windowHours else { return false }
            let left = max(0, -windowHours - dose.hour)
            let right = min(windowHours, windowHours - dose.hour)
            let candidates = [left, right, min(right, max(left, tmax))]
            let visibility = candidates.map { profile(time: $0, elimination: elimination, absorption: absorption) / peak }.max() ?? 0
            return visibility.isFinite && visibility >= 1e-6
        }
        let excluded = doses.count - relevant.count
        guard Set(relevant.map { $0.amount.unit }).count <= 1 else {
            return Curve(points: [], count: relevant.count, excluded: excluded, incompatibleUnits: true)
        }
        guard !relevant.isEmpty else { return Curve(points: [], count: 0, excluded: excluded, incompatibleUnits: false) }
        let sampleCount = Int(windowHours * 4)
        var hours = Set((0...sampleCount * 2).map { -windowHours + Double($0) / 4 })
        let halfHourSampleCount = Int(windowHours * 2)
        for index in 0...halfHourSampleCount * 2 {
            hours.insert(-windowHours + Double(index) / 2)
        }
        for dose in relevant {
            // Sample the rise and decay around every dose, including the exact peak.
            let scale = min(tmax, 1 / min(elimination, absorption))
            for index in 0...32 {
                let hour = dose.hour + tmax * Double(index) / 32
                if (-windowHours...windowHours).contains(hour) { hours.insert(hour) }
            }
            var delta = scale / 16
            for _ in 0..<256 {
                let hour = dose.hour + tmax + delta
                if hour > windowHours { break }
                if hour >= -windowHours { hours.insert(hour) }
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
