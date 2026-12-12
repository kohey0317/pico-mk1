import Foundation

enum HandEntry {
    case idle, interruptReply
}

func handEntry(allowed: Bool, busy: Bool, listening: Bool, replyActive: Bool, firmwareV3: Bool) -> HandEntry? {
    guard allowed, !listening else { return nil }
    if !busy { return .idle }
    return replyActive && firmwareV3 ? .interruptReply : nil
}

func recognizedHandPhrase(_ words:String) -> String? {
    let trimmed=words.trimmingCharacters(in:.whitespacesAndNewlines)
    return trimmed.unicodeScalars.contains{CharacterSet.alphanumerics.contains($0)} ? trimmed : nil
}

struct PlaybackGeneration {
    private var gen=0
    mutating func invalidate() { gen &+= 1 }
    mutating func begin() -> Int { invalidate();return gen }
    func isCurrent(_ candidate:Int) -> Bool { candidate==gen }
}
