import Foundation

nonisolated struct NotePitch: Equatable {
    let noteName: String
    let octave: Int
    let centsOffset: Double

    var fullName: String {
        "\(noteName)\(octave)"
    }
}

nonisolated struct NoteMapper {
    private static let noteNames = [
        "C", "C#", "D", "D#", "E", "F",
        "F#", "G", "G#", "A", "A#", "B"
    ]

    static func pitch(for frequency: Double) -> NotePitch? {
        guard frequency.isFinite, frequency >= 1, frequency <= 100_000 else { return nil }
        let midi = Int(round(12 * log2(frequency / 440.0) + 69))
        let name = noteNames[midi.mod(12)]
        let octave = Int(floor(Double(midi) / 12.0)) - 1
        let reference = Self.frequency(forMidi: midi)
        let cents = 1200 * log2(frequency / reference)
        return NotePitch(noteName: name, octave: octave, centsOffset: cents)
    }

    static func frequency(for noteName: String) -> Double? {
        guard let midi = midiNumber(for: noteName) else { return nil }
        return frequency(forMidi: midi)
    }

    static func midiNumber(for noteName: String) -> Int? {
        let trimmed = noteName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let splitIndex = trimmed.firstIndex(where: { $0.isNumber || $0 == "-" }) else { return nil }
        let pitchClass = String(trimmed[..<splitIndex])
        let octaveString = String(trimmed[splitIndex...])
        guard let pitchIndex = noteNames.firstIndex(of: pitchClass),
              let octave = Int(octaveString), (-4...12).contains(octave) else { return nil }
        return (octave + 1) * 12 + pitchIndex
    }

    static func frequency(forMidi midi: Int) -> Double {
        440.0 * pow(2.0, (Double(midi) - 69) / 12.0)
    }
}

private extension Int {
    nonisolated func mod(_ n: Int) -> Int {
        let r = self % n
        return r >= 0 ? r : r + n
    }
}
