import Foundation

/// A header declaration is an ID, default, range, optional step and optional bilingual label.
/// Keep values by ID so editing the declaration order does not swap the saved controls.
struct EffectParameter: Identifiable {
    let id: String
    let initial: Double
    let range: ClosedRange<Double>
    let step: Double
    let name: String
    let nameZh: String?

    var displayName: String { Lang.isChinese ? nameZh ?? name : name }

    init?(_ declaration: String) {
        let fields = declaration.split(maxSplits: 4, whereSeparator: \.isWhitespace)
        guard fields.count >= 3, fields[0].count <= 48,
              fields[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
              let initial = Double(fields[1]) else { return nil }
        let bounds = fields[2].components(separatedBy: "..")
        guard bounds.count == 2, let low = Double(bounds[0]), let high = Double(bounds[1]),
              low >= -1_000_000, high <= 1_000_000, low < high,
              Float(low) < Float(high), (low...high).contains(initial) else { return nil }
        let span = high - low
        let step = fields.count > 3 ? Double(fields[3]) : span / 100
        guard let step, step > 0, step <= span, span / step <= 10_000 else { return nil }

        self.id = String(fields[0])
        self.initial = initial
        self.range = low...high
        self.step = step
        let labels = fields.count == 5 ? fields[4].split(separator: "|", maxSplits: 1) : []
        self.name = labels.first.map(String.init) ?? id
        self.nameZh = labels.count == 2 ? String(labels[1]) : nil
    }

    func bounded(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return initial }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

enum EffectParameters {
    typealias Preferences = [String: [String: Double]]

    /// Window and preview jobs snapshot these values on the main thread before queueing GPU work.
    static func values(for effect: Effect, settings: Settings = .shared) -> SIMD4<Float> {
        resolve(effect.meta, overrides: settings.effectParameters[effect.id] ?? [:])
    }

    static func resolve(_ meta: EffectMeta, overrides: [String: Double] = [:]) -> SIMD4<Float> {
        var values = SIMD4<Float>.zero
        for (index, parameter) in meta.parameters.prefix(4).enumerated() {
            values[index] = Float(parameter.bounded(overrides[parameter.id]))
        }
        return values
    }
}
