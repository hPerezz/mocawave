import Foundation

nonisolated enum DJSonicOrder {
    private struct Sound {
        let values: [Double]
        let bpm: Int?
        let key: Key?

        init?(_ metadata: DJTrackMetadata) {
            guard let traits = metadata.traits else { return nil }
            let values = [traits.bass, traits.brightness, traits.density, traits.dynamics]
            guard values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
            self.values = values
            bpm = metadata.bpm.flatMap { $0 > 0 ? $0 : nil }
            key = metadata.key.flatMap(Key.init)
        }

        var energy: Double {
            0.30 * values[0] + 0.20 * values[1] + 0.50 * values[2]
        }
    }

    private struct Key {
        let number: Int
        let mode: Character

        init?(_ text: String) {
            let code = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let mode = code.last, mode == "A" || mode == "B",
                  let number = Int(code.dropLast()), (1...12).contains(number) else { return nil }
            self.number = number
            self.mode = mode
        }

        var code: String { "\(number)\(mode)" }

        func distance(to other: Key) -> Double {
            let gap = abs(number - other.number)
            let wheel = min(gap, 12 - gap)
            return min(1, (Double(wheel) + (mode == other.mode ? 0 : 1)) / 4)
        }
    }

    private static let dimensions = ["Bass", "Brightness", "Density", "Dynamics"]

    private static func cost(from source: Sound, to candidate: Sound, desiredEnergy: Double) -> Double {
        let similarity = zip(source.values, candidate.values).reduce(0.0) {
            $0 + pow($1.0 - $1.1, 2)
        } / 4
        let tempo: Double
        if let first = source.bpm, let second = candidate.bpm {
            tempo = min(1, abs(Double(first - second)) / (0.12 * Double(max(first, second))))
        } else {
            tempo = 0.2
        }
        let harmony: Double
        if let first = source.key, let second = candidate.key {
            harmony = first.distance(to: second)
        } else {
            harmony = 0.2
        }
        return 0.56 * sqrt(similarity)
            + 0.24 * tempo
            + 0.15 * harmony
            + 0.05 * abs(candidate.energy - desiredEnergy)
    }

    static func arrange(_ urls: [URL], metadata: [URL: DJTrackMetadata], seed: URL?) -> [URL] {
        var available: [(url: URL, sound: Sound)] = []
        var missing: [URL] = []
        for url in urls {
            if let sound = metadata[url].flatMap(Sound.init) {
                available.append((url, sound))
            } else {
                missing.append(url)
            }
        }
        guard !available.isEmpty else { return missing }
        let count = available.count
        let firstIndex = seed.flatMap { url in available.firstIndex { $0.url == url } }
            ?? available.indices.min { available[$0].sound.energy < available[$1].sound.energy }!
        var current = available.remove(at: firstIndex)
        var result = [current.url]
        let lowEnergy = current.sound.energy
        let peakEnergy = available.map { $0.sound.energy }.max() ?? lowEnergy
        while !available.isEmpty {
            let progress = Double(result.count) / Double(max(1, count - 1))
            let desiredEnergy = lowEnergy + (peakEnergy - lowEnergy) * sin(progress * .pi * 0.8)
            let next = available.indices.min {
                cost(from: current.sound, to: available[$0].sound, desiredEnergy: desiredEnergy)
                    < cost(from: current.sound, to: available[$1].sound, desiredEnergy: desiredEnergy)
            }!
            current = available.remove(at: next)
            result.append(current.url)
        }
        return result + missing
    }

    static func reason(_ from: DJTrackMetadata, _ to: DJTrackMetadata) -> String {
        guard let first = Sound(from), let second = Sound(to) else {
            return "Audio traits unavailable"
        }
        var parts: [String] = []
        let closest = first.values.indices.sorted {
            abs(first.values[$0] - second.values[$0]) < abs(first.values[$1] - second.values[$1])
        }
        for index in closest.prefix(2) {
            let a = Int((first.values[index] * 100).rounded())
            let b = Int((second.values[index] * 100).rounded())
            parts.append("\(dimensions[index]) \(a) → \(b)")
        }
        if let a = first.bpm, let b = second.bpm {
            parts.append("\(a) → \(b) BPM")
        }
        if let a = first.key, let b = second.key {
            parts.append("\(KeyNotation.current.text(a.code)) → \(KeyNotation.current.text(b.code))")
        }
        return parts.joined(separator: " · ")
    }

    static func label(_ track: DJTrackMetadata, among: [DJTrackMetadata]) -> String? {
        guard let sound = Sound(track) else { return nil }
        let context = among.compactMap(Sound.init)
        guard !context.isEmpty else { return nil }
        let names = ["Bass-led", "Bright", "Percussive", "Dynamic"]
        let differences = sound.values.indices.map { index -> Double in
            let mean = context.reduce(0.0) { $0 + $1.values[index] } / Double(context.count)
            return sound.values[index] - mean
        }
        guard let index = differences.indices.max(by: { differences[$0] < differences[$1] }),
              differences[index] >= 0.08 else { return "Balanced" }
        return names[index]
    }
}
