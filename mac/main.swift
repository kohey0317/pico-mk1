import Cocoa
import AVFoundation
import Speech
import Darwin

struct Message: Codable { let role:String; let content:String }
struct Request: Encodable {
    let model="qwen3.5:4b", stream=false, think=false, keep_alive="1m"
    let options=["num_ctx":2048,"num_predict":96]
    let messages:[Message]
}
struct Result: Decodable { let message:Message }
let base=URL(string:"http://127.0.0.1:11439")!
let session=URLSession(configuration: .ephemeral)
func launchOllama() throws -> Process {
    let p=Process();p.executableURL=URL(fileURLWithPath:ProcessInfo.processInfo.environment["PICO_OLLAMA_BIN"] ?? ["/opt/homebrew/bin/ollama","/usr/local/bin/ollama","/Applications/Ollama.app/Contents/Resources/ollama"].first { FileManager.default.isExecutableFile(atPath:$0) } ?? "/usr/local/bin/ollama");p.arguments=["serve"]
    p.environment=ProcessInfo.processInfo.environment.merging([
        "OLLAMA_HOST":"127.0.0.1:11439","OLLAMA_NO_CLOUD":"1",
        "OLLAMA_MODELS":FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ollama/models").path
    ]) { _,v in v }
    p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
    try p.run();return p
}
func query(_ p:Process,_ messages:[Message]) async throws -> String {
    let tags=URLRequest(url:base.appendingPathComponent("api/tags"),timeoutInterval:1)
    var ready=false
    for _ in 0..<40 {
        guard p.isRunning else {throw URLError(.cannotConnectToHost)}
        if let (_,r)=try? await session.data(for:tags),(r as? HTTPURLResponse)?.statusCode==200 {ready=true;break}
        try await Task.sleep(nanoseconds:250_000_000)
    }
    guard ready,p.isRunning else {throw URLError(.cannotConnectToHost)}
    var req=URLRequest(url:base.appendingPathComponent("api/chat"),timeoutInterval:95)
    req.httpMethod="POST";req.setValue("application/json",forHTTPHeaderField:"Content-Type")
    req.httpBody=try JSONEncoder().encode(Request(messages:messages))
    let (data,response)=try await session.data(for:req)
    guard (response as? HTTPURLResponse)?.statusCode==200 else {throw URLError(.badServerResponse)}
    let answer=try JSONDecoder().decode(Result.self,from:data).message.content.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !answer.isEmpty else {throw URLError(.cannotDecodeContentData)}
    return String(answer.prefix(250))
}
// Keep the two explicit names stable without training or writing conversation logs.
func picoIdentityReply(_ input: String) -> String? {
    let question = input.filter { !$0.isWhitespace && !"？?。！!、,".contains($0) }
    switch question {
    case "名前は", "君の名前は", "あなたの名前は", "お名前は", "名前を教えて", "君の名前を教えて", "自己紹介して", "お前の名前は", "君の名前は何", "あなたの名前は何":
        return "ぼくはピコだよ。"
    case "俺の名前は", "僕の名前は", "私の名前は", "ぼくの名前は", "俺の名前わかる", "俺の名前覚えてる", "私の名前を教えて", "俺の名前を覚えてる":
        return "きみの名前はまだ知らないよ。"
    case "二人の名前は", "ふたりの名前は", "君と俺の名前は", "ピコと俺の名前は":
        return "ぼくはピコ。きみの名前はまだ知らないよ。"
    default: return nil
    }
}
func emojiFreeReply(_ text: String) -> String {
    let cleaned = text.filter { character in
        let scalars = character.unicodeScalars
        if scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0x20E3 || $0.value == 0xFE0F }) { return false }
        return !scalars.contains(where: {
            let v = $0.value
            return v >= 0x2000 && v != 0x2122 && $0.properties.isEmoji
        })
    }.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "ごめん、うまく答えられなかった。" : cleaned
}
enum RobotWireMessage: String {
    case identified = "DESKROBOT=1"
    case gestureCap = "GESTURE_CAP=2"
    case feedbackCap = "GESTURE_CAP=3"
    case startleCap = "GESTURE_CAP=4"
    case listen = "HAND_LISTEN=1"
    case release = "HAND_LISTEN=0"
}
struct RobotWireParser {
    private var line: [UInt8] = []
    private var overflow = false
    mutating func accept(_ byte: UInt8) -> RobotWireMessage? {
        if byte == 10 {
            if line.last == 13 { line.removeLast() }
            let result = overflow ? nil : RobotWireMessage(rawValue: String(decoding: line, as: UTF8.self))
            line.removeAll(keepingCapacity: true)
            overflow = false
            return result
        }
        if line.count < 32 { line.append(byte) } else { overflow = true }
        return nil
    }
}
func gestureCanListen(enabled:Bool, connected:Bool, capable:Bool, speechAllowed:Bool,
                      microphoneAllowed:Bool, busy:Bool, listening:Bool) -> Bool {
    enabled && connected && capable && speechAllowed && microphoneAllowed && !busy && !listening
}

final class Wire {
    enum State { case disconnected, handshaking, connected }

    private(set) var state = State.disconnected
    private var fd: Int32 = -1
    private var parser = RobotWireParser()
    private(set) var gestureCapable = false
    private(set) var supportsFeedback = false
    private(set) var supportsStartle = false
    var onGesture: ((RobotWireMessage) -> Void)?
    private var probeSent = false
    private var nextProbe: TimeInterval = 0
    private var deadline: TimeInterval = 0

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
        state = .disconnected
        gestureCapable = false
        supportsFeedback = false
        supportsStartle = false
    }

    func connect() {
        close()
        let port = ProcessInfo.processInfo.environment["PICO_USB_PORT"] ?? FileManager.default.enumerator(atPath: "/dev")?.allObjects.compactMap { $0 as? String }.filter { $0.hasPrefix("cu.usbmodem") }.sorted().first.map { "/dev/" + $0 } ?? "/dev/pico-not-connected"
        guard port.range(of: #"^/dev/cu[.]usbmodem[A-Za-z0-9]+$"#, options:.regularExpression) != nil else {return}
        fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return }
        var settings = termios()
        guard tcgetattr(fd, &settings) == 0 else { close(); return }
        cfmakeraw(&settings)
        guard cfsetspeed(&settings, 115200) == 0 else { close(); return }
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        guard tcsetattr(fd, TCSANOW, &settings) == 0,
              tcflush(fd, TCIFLUSH) == 0 else { close(); return }
        parser = RobotWireParser()
        probeSent = false
        nextProbe = 0
        deadline = ProcessInfo.processInfo.systemUptime + 3
        state = .handshaking
    }

    // Poll from the app timer. The descriptor is nonblocking, and each read is bounded.
    func poll() {
        guard fd >= 0 else { return }
        if state == .handshaking {
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else { close(); return }
            if now >= nextProbe, writeByte(63) {
                probeSent = true
                nextProbe = now + 0.4
            }
        }
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 2048)
        let count = buffer.withUnsafeMutableBytes {
            Darwin.read(fd, $0.baseAddress, $0.count)
        }
        if count > 0 {
            for byte in buffer.prefix(count) {
                guard let event = parser.accept(byte) else {continue}
                switch event {
                case .identified where state == .handshaking && probeSent: state = .connected
                case .gestureCap where state == .connected: gestureCapable = true
                case .feedbackCap where state == .connected: gestureCapable = true; supportsFeedback = true
                case .startleCap where state == .connected: gestureCapable = true; supportsFeedback = true; supportsStartle = true
                case .listen where state == .connected && gestureCapable: onGesture?(.listen)
                case .release where state == .connected && gestureCapable: onGesture?(.release)
                default: break
                }
            }
        } else if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) {
            close()
        }
    }

    func put(_ mode: String) {
        guard let byte = mode.utf8.first else { return }
        putByte(byte)
    }

    func putByte(_ byte: UInt8) {
        guard state == .connected else { return }
        _ = writeByte(byte)
    }

    private func writeByte(_ value: UInt8) -> Bool {
        var byte = value
        let count = Darwin.write(fd, &byte, 1)
        if count < 0 && errno != EAGAIN && errno != EINTR { close() }
        return count == 1
    }
}
@MainActor
final class Robot:NSObject,NSApplicationDelegate {
    var window:NSWindow!
    let listenButton=NSButton(title:"Talk",target:nil,action:nil)
    let gestureButton=NSButton(checkboxWithTitle:"USB接続時に手かざしで聞く",target:nil,action:nil)
    private var gestureLive=false
    private var hand: GestureUtterance?
    let voiceChoice=NSPopUpButton(frame:.zero,pullsDown:false)
    private let voicePreference="pico-reply-voice"
    var selectedVoice: PicoVoice = .e
    let send=NSButton(title:"Send",target:nil,action:nil)
    let reconnect=NSButton(title:"Reconnect USB",target:nil,action:nil)
    let tabletButton=NSButton(title:"Enable Safari Link",target:nil,action:nil)
    let tabletStatus=NSTextField(wrappingLabelWithString:"Wi‑Fi受付は停止中")
    var tablet:TabletLink?
    let input=NSTextField()
    let status=NSTextField(wrappingLabelWithString:"待機中")
    let heard=NSTextField(wrappingLabelWithString:"")
    let response=NSTextField(wrappingLabelWithString:"")
    let port=NSTextField(labelWithString:"")
    let mic=AVAudioEngine()
    let recog=SFSpeechRecognizer(locale:Locale(identifier:"ja-JP"))
    var replyPlayer: AVAudioPlayer?, reply: LocalReply?, replyTimer: Timer?
    var replyStart = 0.0, replyEnd: Double?, lastMouth: UInt8 = 0
    private var playbackGeneration=PlaybackGeneration()
    let wire=Wire()
    let ble=BluetoothLink()
    let scanButton=NSButton(title:"Scan BLE",target:nil,action:nil)
    let candidates=NSPopUpButton(frame:.zero,pullsDown:false)
    let wirelessStatus=NSTextField(wrappingLabelWithString:"Bluetooth未接続")
    var discovered:[(id:UUID,name:String)] = []

    var req:SFSpeechAudioBufferRecognitionRequest?, transcript:SFSpeechRecognitionTask?, process:Process?
    var epoch=0, listening=false, busy=false, allowed=false, words="", mode="I"
    var history:[Message]=[], deadline:Timer?, heartbeat:Timer?
    var nextHeartbeat: TimeInterval = 0
    func label(_ text:String,_ c:String="I"){status.stringValue=text;status.textColor=(c=="S"||c=="L") ? NSColor(srgbRed:0.38,green:0.93,blue:0.72,alpha:1) : NSColor(srgbRed:0.78,green:0.87,blue:0.9,alpha:1);mode=c;wire.put(c=="P" && !wire.supportsFeedback ? "I" : c);ble.send(c=="P" ? "I" : c,0);showLink()}
    func buttons(){
        listenButton.title=listening ? (hand == nil ? "Send voice" : "Cancel") : "Talk"
        voiceChoice.isEnabled = !busy && !listening;listenButton.isEnabled = !busy;send.isEnabled = !busy && !listening;input.isEnabled=send.isEnabled
    }
    private let mint=NSColor(srgbRed:0.38,green:0.93,blue:0.72,alpha:1)
    private let ink=NSColor(srgbRed:0.9,green:0.95,blue:0.97,alpha:1)
    private let muted=NSColor(srgbRed:0.61,green:0.73,blue:0.77,alpha:1)
    private func caption(_ title:String)->NSTextField {
        let f=NSTextField(labelWithString:title);f.font = .monospacedSystemFont(ofSize:11,weight:.semibold);f.textColor=mint;return f
    }
    private func card(_ views:[NSView])->NSView {
        let v=NSView();v.wantsLayer=true
        v.layer?.backgroundColor=NSColor(srgbRed:0.08,green:0.12,blue:0.14,alpha:1).cgColor
        v.layer?.borderWidth=1;v.layer?.borderColor=NSColor(srgbRed:0.19,green:0.27,blue:0.3,alpha:1).cgColor
        v.layer?.cornerRadius=12
        let stack=NSStackView(views:views);stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=10
        stack.translatesAutoresizingMaskIntoConstraints=false;v.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:v.leadingAnchor,constant:16),stack.trailingAnchor.constraint(equalTo:v.trailingAnchor,constant:-16),stack.topAnchor.constraint(equalTo:v.topAnchor,constant:16),stack.bottomAnchor.constraint(equalTo:v.bottomAnchor,constant:-16)])
        return v
    }
    func applicationDidFinishLaunching(_ n:Notification) {
        let title=NSTextField(labelWithString:"ピコとお話し");title.font = .monospacedSystemFont(ofSize:32,weight:.bold);title.textColor=ink
        let help=NSTextField(wrappingLabelWithString:"ローカル会話 · XIAO ESP32-S3");help.font = .systemFont(ofSize:13);help.textColor=muted
        listenButton.target=self;listenButton.action=#selector(toggle)
        gestureButton.target=self;gestureButton.action=#selector(toggleGesture)
        gestureButton.state = .off
        wire.onGesture={[weak self] event in self?.receiveGesture(event)}
        send.target=self;send.action=#selector(typed);send.keyEquivalent="";send.bezelColor=mint
        input.target=self;input.action=#selector(typed);input.placeholderString="Type a message in Japanese…"
        reconnect.target=self;reconnect.action=#selector(link)
        tabletButton.target=self;tabletButton.action=#selector(toggleTablet);tabletStatus.isSelectable=true
        scanButton.target=self;scanButton.action=#selector(toggleBLE)
        candidates.target=self;candidates.action=#selector(selectBLE);candidates.addItem(withTitle:"Select robot")
        ble.onChange={ [weak self] in self?.showWireless() }
        for f in [status,heard,response,port,tabletStatus,wirelessStatus] {f.textColor=muted;f.font = .monospacedSystemFont(ofSize:12,weight:.regular)}
        response.textColor=ink
        for button in [listenButton,send,reconnect,tabletButton,scanButton] {button.controlSize = .large}
        input.controlSize = .large;input.font = .systemFont(ofSize:15)
        input.setContentHuggingPriority(.defaultLow,for:.horizontal)
        let commandRow=NSStackView(views:[input,send]);commandRow.spacing=8
        let micRow=NSStackView(views:[listenButton,status]);micRow.spacing=10
        voiceChoice.addItems(withTitles:PicoVoice.allCases.map(\.title))
        selectedVoice=UserDefaults.standard.string(forKey:voicePreference).flatMap(PicoVoice.init(rawValue:)) ?? .e
        voiceChoice.selectItem(at:PicoVoice.allCases.firstIndex(of:selectedVoice) ?? 0)
        voiceChoice.target=self;voiceChoice.action=#selector(changeVoice)
        voiceChoice.setAccessibilityLabel("ピコの声")
        let voiceRow=NSStackView(views:[caption("声"),voiceChoice,caption("VOICEVOX:あいえるたん")]);voiceRow.spacing=9
        let console=card([caption("01 / CONVERSATION"),commandRow,micRow,gestureButton,voiceRow,heard,response])
        for v in [commandRow,micRow,heard,response] {v.widthAnchor.constraint(equalTo:console.widthAnchor,constant:-32).isActive=true}
        response.heightAnchor.constraint(greaterThanOrEqualToConstant:72).isActive=true
        let radioRow=NSStackView(views:[scanButton,candidates]);radioRow.spacing=7
        let connections=card([caption("02 / DEVICE LINK"),radioRow,wirelessStatus,reconnect,port])
        let lan=card([caption("03 / SAFARI REMOTE"),tabletButton,tabletStatus])
        for (label,panel) in [(wirelessStatus,connections),(port,connections),(tabletStatus,lan)] {label.widthAnchor.constraint(equalTo:panel.widthAnchor,constant:-32).isActive=true}
        let cards=NSStackView(views:[console,connections,lan]);cards.orientation = .vertical;cards.alignment = .leading;cards.spacing=12
        for panel in [console,connections,lan] {panel.widthAnchor.constraint(equalTo:cards.widthAnchor).isActive=true}
        let stack=NSStackView(views:[caption("DESKTOP ROBOT / LOCAL CONSOLE"),title,help,cards])
        stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=9
        let base=NSView(frame:NSRect(x:0,y:0,width:580,height:710))
        base.appearance=NSAppearance(named:.darkAqua);base.wantsLayer=true
        base.layer?.backgroundColor=NSColor(srgbRed:0.043,green:0.075,blue:0.092,alpha:1).cgColor
        stack.translatesAutoresizingMaskIntoConstraints=false;base.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:base.leadingAnchor,constant:22),stack.trailingAnchor.constraint(equalTo:base.trailingAnchor,constant:-22),stack.topAnchor.constraint(equalTo:base.topAnchor,constant:20),cards.widthAnchor.constraint(equalTo:stack.widthAnchor)])
        window=NSWindow(contentRect:base.frame,styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.appearance=base.appearance;window.title="ピコとお話し";window.contentView=base;window.center()
        if let index=CommandLine.arguments.firstIndex(of:"--console-screenshot"),CommandLine.arguments.indices.contains(index+1){
            response.stringValue="ピコ：こんにちは。何から話そうか？";heard.stringValue="きみ：こんにちは"
            port.stringValue="USB  ·  未接続"; wirelessStatus.stringValue="BLE  ·  未接続"
            base.layoutSubtreeIfNeeded()
            if let rep=base.bitmapImageRepForCachingDisplay(in:base.bounds){
                base.cacheDisplay(in:base.bounds,to:rep)
                if let data=rep.representation(using:.png,properties:[:]){
                    try? data.write(to:URL(fileURLWithPath:CommandLine.arguments[index+1]))
                }
            }
            exit(0)
        }
        window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        if selectedVoice != .e {warmVoice()}
        link()
        heartbeat=Timer.scheduledTimer(withTimeInterval:0.1,repeats:true){[weak self] _ in
            Task { @MainActor in self?.pollLink() }
        }
    }

    @objc func toggleBLE() {
        if ble.ready {ble.close();return}
        ble.scan()
    }

    @objc func selectBLE() {
        let i=candidates.indexOfSelectedItem-1
        guard discovered.indices.contains(i) else {return}
        ble.choose(discovered[i].id)
    }

    func showWireless() {
        wirelessStatus.stringValue=ble.status
        scanButton.title=ble.ready ? "Disconnect BLE" : "Scan BLE"
        let next=ble.found
        if discovered.map({$0.id}) != next.map({$0.id}) {
            discovered=next;candidates.removeAllItems()
            candidates.addItem(withTitle:"Select robot")
            candidates.addItems(withTitles:next.map{$0.name});candidates.selectItem(at:0)
        }
    }

    @objc func toggleTablet(){
        if let tablet {tablet.end();return}
        guard let host=TabletLink.wifiAddress() else{
            tabletStatus.stringValue="Macを自宅のWi‑Fiにつないでから、もう一度押してください。"
            return
        }
        do{
            let new=try TabletLink(host:host){[weak self] text in
                guard let self,!self.busy,!self.listening else{return false}
                self.talk(text);return true
            }
            new.status={ [weak self] text in
                guard let self else{return}
                self.tabletStatus.stringValue=text
                if !text.hasPrefix("Safari:"){
                    self.tablet=nil
                    self.tabletButton.title="Enable Safari Link"
                }
            }
            tablet=new;tabletButton.title="Stop Safari Link";tabletStatus.stringValue="Wi‑Fi受付を準備中…";new.start()
        } catch {tabletStatus.stringValue="Wi‑Fi受付を開始できませんでした。"}
    }

    @objc func link() {
        cancelHand("USB再接続のため、聞き取りを取り消しました。")
        if gestureLive {wire.put("X");gestureLive=false}
        gestureButton.state = .off
        wire.connect()
        nextHeartbeat = 0
        pollLink()
    }

    func pollLink() {
        wire.poll();ble.tick()
        if wire.state == .disconnected, gestureButton.state == .on {
            cancelHand("USBが外れたため、聞き取りを取り消しました。")
            gestureButton.state = .off
            if !busy && !listening {status.stringValue="USBが外れたため、手かざし待機をオフにしました。"}
        }
        let now = ProcessInfo.processInfo.systemUptime
        if wire.state == .connected, now >= nextHeartbeat {
            wire.put(mode=="P" && !wire.supportsFeedback ? "I" : mode)
            syncGesture(repeatHeartbeat:true)
            nextHeartbeat = now + 1
        }
        syncGesture()
        showLink()
    }

    private func gestureEntry() -> HandEntry? {
        let armed=gestureCanListen(enabled:gestureButton.state == .on, connected:wire.state == .connected,
                         capable:wire.gestureCapable,
                         speechAllowed:SFSpeechRecognizer.authorizationStatus() == .authorized,
                         microphoneAllowed:AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
                         busy:false,listening:false)
        return handEntry(allowed:armed,busy:busy,listening:listening,
                         replyActive:mode=="S" && replyPlayer != nil, firmwareV3:wire.supportsFeedback)
    }

    private func syncGesture(repeatHeartbeat:Bool=false) {
        let next=gestureEntry() != nil || (hand?.held == true && gestureButton.state == .on &&
            wire.state == .connected && wire.gestureCapable)
        if next && (!gestureLive || repeatHeartbeat) {wire.put("G")}
        if !next && gestureLive {wire.put("X")}
        gestureLive=next
    }

    @objc private func toggleGesture() {
        if gestureButton.state == .on {
            guard wire.state == .connected && wire.gestureCapable else {
                gestureButton.state = .off
                status.stringValue="手かざし対応ファームウェアのピコをUSBでつないでください。"
                return
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized,
                  AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
                gestureButton.state = .off
                status.stringValue="先に「Talk」で音声認識とマイクを許可してください。"
                return
            }
            status.stringValue="手かざし待機中。手をいったん離してから近づけます。"
        } else {
            cancelHand("手かざし待機をオフにしました。")
            if !busy && !listening {status.stringValue="手かざし待機をオフにしました。"}
        }
        syncGesture()
    }

    private func cancelHand(_ message:String) {
        guard hand != nil else{return}
        clearCapture()
        wire.put("X");gestureLive=false
        label(message)
    }
    private func receiveGesture(_ event:RobotWireMessage) {
        if event == .release {
            guard gestureLive,gestureButton.state == .on,var state=hand,state.held,state.token==epoch else{return}
            let final=state.release(now:ProcessInfo.processInfo.systemUptime);hand=state
            if final {finish(state.token)} else {stop()}
            syncGesture()
            return
        }
        guard gestureLive,let entry=gestureEntry(),let recog,recog.supportsOnDeviceRecognition else{return}
        if entry == .interruptReply {
            // Stop the old output before the new capture can acquire the microphone.
            clearReply()
            busy=false
        }
        start(recog,gesture:true)
        if entry == .interruptReply && listening && wire.supportsStartle {wire.put("B")}
        syncGesture()
    }

    func showLink() {
        let message: String
        switch wire.state {
        case .disconnected: message = "XIAO未接続。Macだけでも会話できます。"
        case .handshaking: message = "XIAOの応答を確認中…"
        case .connected: message = "XIAOに接続済み"
        }
        if port.stringValue != message { port.stringValue = message }
    }

    @objc func toggle(){
        if listening {
            if hand != nil {cancelHand("聞き取りを取り消しました。")} else {stop()}
            return
        }
        guard !busy,let recog else{return}
        if allowed {start(recog);return}
        busy=true;buttons();label("音声認識とマイクの許可を確認中…")
        SFSpeechRecognizer.requestAuthorization { [weak self] a in
            guard a == .authorized else {Task { @MainActor in self?.permissions(false) };return}
            AVCaptureDevice.requestAccess(for:.audio) { yes in Task { @MainActor in self?.permissions(yes) } }
        }
    }
    func permissions(_ okay:Bool){
        busy=false;allowed=okay;buttons()
        label(okay ? "許可しました。「話す」を押してください。" : "音声の許可がありません。設定で許可するか、文字で試せます。")
    }
    func start(_ r:SFSpeechRecognizer,gesture:Bool=false){
        guard r.supportsOnDeviceRecognition else {label("日本語の端末内音声認識が使えません。文字で試せます。");return}
        let node=mic.inputNode,format=node.outputFormat(forBus:0)
        guard format.sampleRate>0 && format.channelCount>0 else{label("マイク入力が見つかりません。");return}
        let buffer=SFSpeechAudioBufferRecognitionRequest()
        buffer.requiresOnDeviceRecognition=true;buffer.shouldReportPartialResults=true
        req=buffer;epoch+=1;let token=epoch
        hand=gesture ? GestureUtterance(token:token) : nil
        words="";response.stringValue="";heard.stringValue=""
        listening=true;buttons()
        label(gesture ? "● マイク使用中。手を離すと送信します。" : "● マイク使用中。「話し終わった」で送信","L")
        node.installTap(onBus:0,bufferSize:1024,format:format){ a,_ in buffer.append(a) }
        transcript=r.recognitionTask(with:buffer){ [weak self] result,error in
            let text=result?.bestTranscription.formattedString
            let done=result?.isFinal == true || error != nil
            let failure=error as NSError?
            // Apple Speech's no-speech outcome is distinct from recognizer/permissions errors.
            let captureFailed=failure.map { !($0.domain=="kAFAssistantErrorDomain" && $0.code==1110) } ?? false
            Task { @MainActor in
                guard let self,self.epoch==token else{return}
                if captureFailed {self.hand?.markCaptureFailure()}
                if let text,!text.isEmpty {self.words=text;self.heard.stringValue="きみ："+text}
                if done {
                    if var state=self.hand {
                        let send=state.finalized();self.hand=state
                        if send {self.finish(token)}
                    } else {self.finish(token)}
                }
            }
        }
        do {mic.prepare();try mic.start()} catch {clearCapture();label("マイクを開始できませんでした。");return}
        hand?.audioStarted(now:ProcessInfo.processInfo.systemUptime)
        deadline=Timer.scheduledTimer(withTimeInterval:18,repeats:false){[weak self] _ in
            Task { @MainActor in
                guard let self,self.epoch==token,self.listening else{return}
                if gesture {
                    guard self.hand?.held == true else{return}
                    self.cancelHand("18秒で聞き取りを取り消しました。手を離してから、もう一度お試しください。")
                } else {self.stop()}
            }
        }
    }
    func removeTap(){if listening {mic.stop();mic.inputNode.removeTap(onBus:0);listening=false}}
    func stop(){
        guard listening else{return}
        removeTap();deadline?.invalidate();req?.endAudio()
        busy=true;buttons();label("聞いた言葉を確認中…","T")
        let token=epoch
        let grace: TimeInterval = (hand != nil && recognizedHandPhrase(words)==nil) ? 0.65 : 2
        deadline=Timer.scheduledTimer(withTimeInterval:grace,repeats:false){[weak self] _ in Task { @MainActor in self?.finish(token) } }
    }
    func clearCapture(){
        epoch+=1;removeTap();hand=nil;deadline?.invalidate();deadline=nil;transcript?.cancel();transcript=nil;req=nil
        busy=false;buttons()
    }
    func finish(_ token:Int){
        guard token==epoch else{return}
        guard hand?.held != true else{return}
        let capture=hand
        let text=words.trimmingCharacters(in:.whitespacesAndNewlines)
        clearCapture()
        if let capture, recognizedHandPhrase(text)==nil {
            if !capture.canShowPuzzled {
                label(capture.captureFailed ? "音声認識を続けられませんでした。もう一度試せます。" : "手かざし待機中。")
                syncGesture()
                return
            }
            label("…？ もう一度、手をかざして話してね。","P")
            syncGesture()
            let current=epoch
            Task { @MainActor [weak self] in
                try? await Task.sleep(for:.milliseconds(1800))
                guard let self,self.epoch==current,self.mode=="P" else{return}
                self.label("手かざし待機中。")
            }
            return
        }
        guard !text.isEmpty else {label("言葉を聞き取れませんでした。文字でも試せます。");return}
        talk(text)
    }
    private func warmVoice() {
        Task.detached(priority:.utility){PicoVoiceWorker.shared.warm()}
    }
    @objc private func changeVoice(){
        let i=voiceChoice.indexOfSelectedItem
        guard PicoVoice.allCases.indices.contains(i) else {return}
        selectedVoice=PicoVoice.allCases[i]
        UserDefaults.standard.set(selectedVoice.rawValue,forKey:voicePreference)
        if selectedVoice != .e {warmVoice()}
    }
    @objc func typed(){
        guard !busy && !listening else{return}
        let text=input.stringValue.trimmingCharacters(in:.whitespacesAndNewlines);guard !text.isEmpty else{return}
        input.stringValue="";talk(text)
    }
    func talk(_ text:String){
        let text=String(text.prefix(400))
        busy=true;buttons();heard.stringValue="きみ："+text;response.stringValue=""
        label("考え中… 初回はモデルの読み込みに時間がかかります。","T")
        let system=Message(role:"system",content:"あなたの名前は「ピコ」。目の前で話している持ち主の名前は知らないので推測しないこと。名前を聞かれたら、自分の名前だけ答えてください。あなたは机にいる小さなロボット。親しみやすい日本語で短い1〜2文でふつうの会話として話してください。箇条書きと敬語の重ね使いは避け、自然な句読点を使ってください。絵文字、顔絵文字、旗の絵文字や装飾記号は入れず、言葉だけで答えてください。")
        let user=Message(role:"user",content:text)
        let voice=selectedVoice
        Task {
            do {
                let answer: String
                if let identity=picoIdentityReply(text) { answer=identity }
                else {
                    if process?.isRunning != true { process=try launchOllama() }
                    guard let process else{throw URLError(.cannotConnectToHost)}
                    answer=emojiFreeReply(try await query(process,[system]+history+[user]))
                }
                history=Array((history+[user,Message(role:"assistant",content:answer)]).suffix(6))
                response.stringValue="ピコ："+answer
                do {
                    let spoken = try await Task.detached(priority:.userInitiated) { try LocalReply.render(answer,voice:voice) }.value
                    try playReply(spoken)
                } catch {
                    done("音声を準備できませんでした。返事は画面で読めます。")
                }
            } catch {done("ローカルの会話モデルが応答しませんでした。")}
        }
    }
    func playReply(_ audio: LocalReply) throws {
        let player=try AVAudioPlayer(data:audio.audio)
        guard player.prepareToPlay() else { throw CocoaError(.fileReadCorruptFile) }
        reply=audio; replyPlayer=player; replyEnd=nil
        // Device time and player time are from the same real audio output clock.
        let delay=0.10
        replyStart=ProcessInfo.processInfo.systemUptime+delay
        label("話しています","S")
        wire.putByte(53);ble.send("S",5)
        guard player.play(atTime:player.deviceCurrentTime+delay) else {
            clearReply(); throw CocoaError(.fileReadUnknown)
        }
        let generation=playbackGeneration.begin()
        syncGesture()
        let timer=Timer(timeInterval:LocalReply.step,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tickReply(generation) }
        }
        replyTimer=timer
        RunLoop.main.add(timer, forMode:.common)
    }

    func tickReply(_ generation:Int) {
        guard playbackGeneration.isCurrent(generation),mode=="S",let player=replyPlayer, let reply else { return }
        let now=ProcessInfo.processInfo.systemUptime
        let level:UInt8
        if now<replyStart {
            level=5
        } else if player.isPlaying {
            level=reply.mouth(at:player.currentTime)
        } else {
            if replyEnd == nil { replyEnd=now }
            if now-(replyEnd ?? now)>=0.13 { clearReply();done();return }
            level=5
        }
        lastMouth=level
        wire.putByte(48+lastMouth);ble.send("S",lastMouth)
    }

    func clearReply() {
        playbackGeneration.invalidate()
        replyTimer?.invalidate();replyTimer=nil;replyPlayer?.stop();replyPlayer=nil;reply=nil
    }

    func done(_ text:String="待機中"){busy=false;buttons();label(text)}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
    func applicationWillTerminate(_ n:Notification){
        wire.put("X");tablet?.end();clearCapture();clearReply();heartbeat?.invalidate();wire.put("I");wire.close();ble.close()
        PicoVoiceWorker.shared.shutdown()
        if let process,process.isRunning {process.terminate()}
    }
}
if CommandLine.arguments.contains("--voice-self-test") {
    precondition(PicoVoice.allCases == [.e,.eExpressive])
    precondition((PicoVoice(rawValue:"kyoko") ?? .e) == .e)
    defer { PicoVoiceWorker.shared.shutdown() }
    do {
        let phrase="おかえり、きみ。ぼくは、ピコだよ。うん、聞こえたよ。今日は何を話そうか？"
        var baseline: Data?
        for voice in PicoVoice.allCases {
            let started=ProcessInfo.processInfo.systemUptime
            let audio=try LocalReply.render(phrase,voice:voice)
            let player=try AVAudioPlayer(data:audio.audio)
            precondition(player.duration > 2 && player.duration < 15)
            precondition(audio.levels.contains(where:{ (1...4).contains($0) }))
            if voice == .e {
                baseline=audio.audio
            } else if voice == .eExpressive {
                precondition(baseline != audio.audio)
            }
            print("PASS \(voice.rawValue) duration=\(player.duration) render=\(ProcessInfo.processInfo.systemUptime-started) mouth=\(audio.levels.count)")
        }
        PicoVoiceWorker.shared.shutdown()
        exit(0)
    } catch {
        PicoVoiceWorker.shared.shutdown()
        print("Voice self-test failed: \(error)")
        exit(1)
    }
} else if CommandLine.arguments.contains("--identity-self-test") {
    precondition(picoIdentityReply("君の名前は？") == "ぼくはピコだよ。")
    precondition(picoIdentityReply("俺の名前は？") == "きみの名前はまだ知らないよ。")
    precondition(picoIdentityReply("君と俺の名前は？") == "ぼくはピコ。きみの名前はまだ知らないよ。")
    precondition(picoIdentityReply("ロボットの名前について話そう") == nil)
    print("PASS Pico identity, owner identity, and non-identity passthrough")
    exit(0)
} else if CommandLine.arguments.contains("--wifi-probe") {
    print(TabletLink.wifiAddress() ?? "NO_PRIVATE_WIFI_ADDRESS")
    exit(0)
} else if CommandLine.arguments.contains("--lan-self-test") {
    Task { @MainActor in
        do {
            var received:[String]=[]
            let link=try TabletLink(host:"127.0.0.1"){ text in
                received.append(text);return received.count==1
            }
            link.start()
            try await Task.sleep(nanoseconds:250_000_000)
            guard let address=link.address,let home=URL(string:address),let send=URL(string:address+"/say") else{exit(3)}
            let (page,pageResponse)=try await URLSession.shared.data(from:home)
            guard (pageResponse as? HTTPURLResponse)?.statusCode==200,String(decoding:page,as:UTF8.self).contains("ロボに送る") else{exit(4)}
            func post(_ code:String,_ text:String,_ origin:String?=nil) async throws -> Int {
                var r=URLRequest(url:send);r.httpMethod="POST"
                r.setValue("application/json",forHTTPHeaderField:"Content-Type")
                r.setValue(code,forHTTPHeaderField:"X-DeskRobot-Code")
                if let origin {r.setValue(origin,forHTTPHeaderField:"Origin")}
                r.httpBody=try JSONSerialization.data(withJSONObject:["text":text])
                return (try await URLSession.shared.data(for:r).1 as? HTTPURLResponse)?.statusCode ?? 0
            }
            let wrong=try await post("invalid","こんにちは"), cross=try await post(link.pin,"こんにちは","http://other.test")
            let blank=try await post(link.pin," "), long=try await post(link.pin,String(repeating:"a",count:401))
            let valid=try await post(link.pin,"こんにちは",address), busy=try await post(link.pin,"もう一度",address)
            guard [wrong,cross,blank,long,valid,busy]==[403,403,400,400,202,409],received==["こんにちは","もう一度"] else{print("Unexpected",wrong,cross,blank,long,valid,busy,received.count);exit(5)}
            link.end(); print("LAN_UI_OK: pairing, origin, bounds, Japanese delivery, busy; isolated loopback");exit(0)
        } catch {print(error);exit(6)}
    }
    dispatchMain()
 } else if CommandLine.arguments.contains("--gesture-self-test") {
    var parser=RobotWireParser()
    let testLines=Array(("DESKROBOT=1\r\nGESTURE_CAP=1\nGESTURE_CAP=2\nGESTURE_CAP=3\nGESTURE_CAP=4\nms=123456789123456789123456789123456789 HAND_LISTEN=1\n" +
                         "HAND_LISTEN=1x\nHAND_LISTEN=1\r\nHAND_LISTEN=0\nTALK=I\n").utf8)
    let events=testLines.compactMap {parser.accept($0)}
    precondition(events == [.identified,.gestureCap,.feedbackCap,.startleCap,.listen,.release])
    for bits in 0..<128 {
        func b(_ bit:Int)->Bool {bits & (1<<bit) != 0}
        let expected=bits == 31
        precondition(gestureCanListen(enabled:b(0),connected:b(1),capable:b(2),speechAllowed:b(3),
                                      microphoneAllowed:b(4),busy:b(5),listening:b(6)) == expected)
    }
    var fast=GestureUtterance(token:1)
    precondition(!fast.finalized() && fast.held)
    precondition(fast.release() && !fast.held && !fast.release())
    var slow=GestureUtterance(token:2)
    precondition(!slow.release() && !slow.held && slow.finalized() && fast.token != slow.token)
    precondition(handEntry(allowed:true,busy:true,listening:false,replyActive:true,firmwareV3:true) == .interruptReply)
    precondition(handEntry(allowed:true,busy:true,listening:false,replyActive:true,firmwareV3:false) == nil)
    precondition(handEntry(allowed:false,busy:true,listening:false,replyActive:true,firmwareV3:true) == nil)
    precondition(handEntry(allowed:true,busy:true,listening:false,replyActive:false,firmwareV3:true) == nil)
    precondition(handEntry(allowed:true,busy:false,listening:true,replyActive:false,firmwareV3:true) == nil)
    precondition(handEntry(allowed:true,busy:false,listening:false,replyActive:false,firmwareV3:true) == .idle)
    precondition(recognizedHandPhrase(" \n…？") == nil)
    precondition(recognizedHandPhrase(" こんちは。 ") == "こんちは。")
    var playback=PlaybackGeneration()
    let old=playback.begin()
    precondition(playback.isCurrent(old))
    playback.invalidate()
    precondition(!playback.isCurrent(old))
    let next=playback.begin()
    precondition(!playback.isCurrent(old) && playback.isCurrent(next))
    var brief=GestureUtterance(token:3)
    brief.audioStarted(now:10)
    precondition(!brief.release(now:11.999) && !brief.canShowPuzzled)
    var long=GestureUtterance(token:4)
    long.audioStarted(now:0)
    precondition(!long.canShowPuzzled)
    precondition(!long.release(now:2) && long.canShowPuzzled)
    long.markCaptureFailure()
    precondition(!long.canShowPuzzled)
    var unstarted=GestureUtterance(token:5)
    precondition(!unstarted.release(now:10) && !unstarted.canShowPuzzled)
    print("PASS USB v2-v4, interrupt-only and generation guards, no-question short capture and technical failures, long no-speech threshold")
    exit(0)
} else if CommandLine.arguments.contains("--emoji-self-test") {
    let examples = [
        ("こんにちは😊。", "こんにちは。"),
        ("OK👍🏽、👩‍💻テスト🇯🇵。", "OK、テスト。"),
        ("12時半に、3回。#計画 ©2026", "12時半に、3回。#計画 ©2026"),
        ("さっきの1️⃣と☀️！", "さっきのと！"),
        ("😊✨", "ごめん、うまく答えられなかった。"),
        ("（はい）— それでOK！", "（はい）— それでOK！")
    ]
    for (input, expected) in examples {
        guard emojiFreeReply(input) == expected else { print("FILTER_MISMATCH", emojiFreeReply(input)); exit(2) }
    }
    print("Japanese text, numerals, punctuation and emoji clusters verified")
    exit(0)
} else if CommandLine.arguments.contains("--ble-self-test") {
    precondition(RobotFrame.encode(83,4)==Data([83,4]))
    precondition(RobotFrame.encode(73,0)==Data([73,0]))
    precondition(RobotFrame.encode(73,1)==nil && RobotFrame.encode(100,0)==nil && RobotFrame.encode(83,6)==nil)
    print("BLE two-byte phase/mouth frame OK; no Bluetooth device accessed")
} else if CommandLine.arguments.contains("--mouth-self-test") {
    do {
        let a=try LocalReply.render("こんにちは。今日は、声に合わせて口を動かすよ。どうかな？")
        let opened=Set(a.levels.filter{ $0>0 && $0<5 })
        guard a.audio.count>1000, opened.count>=3, a.mouth(at:-0.10)==5,
              a.mouth(at:200)==5, a.levels.contains(0) else { exit(2) }
        print("LOCAL_KYOKO_PCM",a.audio.count,"bytes,",a.levels.count,"frames, mouth levels",opened.sorted(),", phrase smile and neutral edges OK")
        exit(0)
    } catch { print("MOUTH_TEST_FAILED (error)");exit(1) }
} else if CommandLine.arguments.contains("--self-test") {
    Task {
        do {
            let p=try launchOllama()
            do {
                let a=try await query(p,[Message(role:"user",content:"日本語の短い挨拶を一つ返して")])
                print("MODEL_OK \(a)")
                if p.isRunning {p.terminate()}
                print("VOICE_JA \(AVSpeechSynthesisVoice(language:"ja-JP") != nil)")
                exit(0)
            } catch {if p.isRunning {p.terminate()};throw error}
        } catch {print("TEST_FAILED \(error)");exit(1)}
    }
    dispatchMain()
} else {
    MainActor.assumeIsolated {
        let app=NSApplication.shared
        let robot=Robot()
        app.delegate=robot;app.setActivationPolicy(.regular);app.run()
    }
}
