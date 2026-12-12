import Foundation
import AVFoundation

struct LocalReply {
    let audio: Data
    let levels: [UInt8]
    static let step = 1.0 / 30

    func mouth(at time: Double) -> UInt8 {
        if time < 0 { return 5 }
        let i = Int(time / Self.step)
        return i < levels.count ? levels[i] : 5
    }

    static func render(_ text: String, voice: PicoVoice = .e) throws -> Self {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:dir) }
        let wav = dir.appendingPathComponent("reply.wav")
        let audio=try PicoVoiceWorker.shared.render(text,voice:voice)
        try audio.write(to:wav)
        let file = try AVAudioFile(forReading:wav, commonFormat:.pcmFormatFloat32, interleaved:false)
        guard file.length > 0, file.length <= Int64(file.processingFormat.sampleRate*120),
              let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into:pcm)
        guard let channel = pcm.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        let rate = file.processingFormat.sampleRate, samples = Int(pcm.frameLength)
        guard samples > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let frameCount = Int(ceil(Double(samples)/rate/Self.step))
        var levels = [UInt8](); levels.reserveCapacity(frameCount)
        var env=0.0,lastVoice = -1.0,candidate=0.0; var opened=false
        for i in 0..<frameCount {
            let t = Double(i)*Self.step, center = Int(t*rate)
            let from=max(0,center-Int(rate*0.010)),to=min(samples,center+Int(rate*0.019))
            var sq=0.0,peak=0.0
            for j in from..<to {
                let v = Double(channel[j])*32768
                sq+=v*v; peak=max(peak,abs(v))
            }
            let rms=sqrt(sq/Double(max(1,to-from)))
            let soft = min(1.0,max(0,(sqrt(rms)-sqrt(115))/(sqrt(2600)-sqrt(115))))
            if rms>=125 && peak>=270 { lastVoice=t; if !opened { candidate+=Self.step } }
            else if !opened { candidate=0 }
            if !opened && (rms>=250 || candidate>=0.055) { opened=true }
            if opened && t-lastVoice>0.15 { opened=false; candidate=0 }
            let neighbor=opened ? max(soft,0.18) : 0
            env+=(neighbor-env)*(neighbor>env ? 0.45 : 0.25)
            levels.append(!opened && env<0.10 ? 0 : env<0.31 ? 1 : env<0.49 ? 2 : env<0.69 ? 3 : 4)
        }
        // Internal phrase gaps use the original smile; neutral eyelid-independent
        // line is reserved for the edges of each reply.
        if let first = levels.firstIndex(where: {$0>0}), let last = levels.lastIndex(where: {$0>0}) {
            for i in 0..<first { levels[i]=5 }
            for i in (last+1)..<levels.count { levels[i]=5 }
        }
        return Self(audio:try Data(contentsOf:wav),levels:levels)
    }
}
