import Foundation
import Darwin

enum PicoVoice: String, CaseIterable {
    case e, eExpressive
    var title: String {
        switch self {
        case .e: return "E · あいえるたん"
        case .eExpressive: return "E · あいえるたん（抑揚あり）"
        }
    }
}

final class PicoVoiceWorker: @unchecked Sendable {
    static let shared = PicoVoiceWorker()
    private let lock = NSLock()
    private var process: Process?, input: FileHandle?, output: FileHandle?

    private func clear() {
        try? input?.close(); try? output?.close()
        if let process, process.isRunning { process.terminate() }
        process=nil; input=nil; output=nil
    }

    private func connect() throws {
        if process?.isRunning == true { return }
        clear()
        let root = ProcessInfo.processInfo.environment["PICO_VOICE_RUNTIME"]
            .map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Pico/Voice")
        guard let script=Bundle.main.url(forResource:"PicoVoiceWorker",withExtension:"py") else {throw CocoaError(.fileNoSuchFile)}
        let proc=Process(), writer=Pipe(), reader=Pipe()
        guard fcntl(writer.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1) == 0
        else { throw CocoaError(.fileWriteUnknown) }
        proc.executableURL=root.appendingPathComponent("venv/bin/python")
        proc.arguments=["-I","-B",script.path,root.path]
        proc.standardInput=writer;proc.standardOutput=reader;proc.standardError=FileHandle.nullDevice
        try proc.run()
        process=proc;input=writer.fileHandleForWriting;output=reader.fileHandleForReading
    }

    func warm() {
        lock.lock();defer {lock.unlock()}
        try? connect()
    }

    func render(_ text:String, voice:PicoVoice) throws -> Data {
        lock.lock();defer {lock.unlock()}
        do {
            try connect()
            guard let input,let output else {throw CocoaError(.fileReadUnknown)}
            var request=try JSONSerialization.data(withJSONObject:["voice":voice.rawValue,"text":String(text.prefix(500))])
            request.append(10)
            try input.write(contentsOf:request)
            let header=try Self.read(4,output)
            let count=header.reduce(0){($0 << 8) | Int($1)}
            guard count>44,count<=6_000_000 else {throw CocoaError(.fileReadCorruptFile)}
            return try Self.read(count,output)
        } catch { clear();throw error }
    }

    private static func read(_ count:Int,_ file:FileHandle) throws -> Data {
        var bytes=Data();bytes.reserveCapacity(count)
        while bytes.count<count {
            guard let chunk=try file.read(upToCount:min(65536,count-bytes.count)),!chunk.isEmpty
            else {throw CocoaError(.fileReadCorruptFile)}
            bytes.append(chunk)
        }
        return bytes
    }

    func shutdown() {
        if lock.try() {defer {lock.unlock()};clear()}
        // During synthesis, process exit closes the pipe and the worker then exits.
    }
}
