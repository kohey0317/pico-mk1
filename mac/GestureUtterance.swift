struct GestureUtterance {
    let token: Int
    private(set) var held=true
    private var speechDone=false
    private var audioStartedAt:Double?
    private var duration:Double = 0
    private(set) var captureFailed = false
    mutating func audioStarted(now:Double) { audioStartedAt=now }
    mutating func markCaptureFailure() { captureFailed=true }
    var canShowPuzzled: Bool { !held && !captureFailed && duration >= 2 }

    mutating func release(now:Double=0) -> Bool {
        guard held else{return false}
        held=false
        if let audioStartedAt { duration=max(0,now-audioStartedAt) }
        return speechDone
    }
    mutating func finalized() -> Bool {
        speechDone=true
        return !held
    }
}
