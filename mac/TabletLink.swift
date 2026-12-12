
import Foundation
import Network
import Darwin

@MainActor final class TabletLink {
    private let listener: NWListener
    private let host: String
    private var sockets:[UUID:NWConnection]=[:]
    private let accepted:(String)->Bool
    let pin=String(Int.random(in:100000...999999))
    private var bad=0
    private var expiry:Timer?
    var status:((String)->Void)?
    init(host: String, accepted:@escaping (String)->Bool) throws {
        self.host=host
        self.accepted=accepted
        let p=NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(host),port:.any)
        self.listener=try NWListener(using:p)
    }
    nonisolated static func wifiAddress()->String? {
        var first:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first)==0, let first else{return nil}
        defer {freeifaddrs(first)}
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let entry=ptr {
            let a=entry.pointee
            ptr=a.ifa_next
            guard String(cString:a.ifa_name)=="en0",let addr=a.ifa_addr,addr.pointee.sa_family==UInt8(AF_INET) else{continue}
            var buf=[CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(addr,socklen_t(addr.pointee.sa_len),&buf,socklen_t(buf.count),nil,0,NI_NUMERICHOST)==0 else{continue}
            let ip=String(cString:buf), oct=ip.split(separator:".").compactMap{Int($0)}
            if oct.count==4&&(oct[0]==10||(oct[0]==192&&oct[1]==168)||(oct[0]==172&&(16...31).contains(oct[1]))) {return ip}
        }
        return nil
    }
    var address:String? { listener.port.map{"http://\(host):\($0.rawValue)"} }
    func start() {
        listener.stateUpdateHandler={ [weak self] state in
            Task { @MainActor in
                guard let self else{return}
                if case .ready = state,let address=self.address { self.status?("Safari: \(address)   接続コード: \(self.pin)") }
                if case .failed = state {self.end("Wi‑Fi受付を開始できませんでした。")}
            }
        }
        listener.newConnectionHandler={ [weak self] c in
            Task { @MainActor in
                guard let self,self.sockets.count<12 else{c.cancel();return}
                let id=UUID();self.sockets[id]=c;c.start(queue:.main)
                self.receive(id,Data())
                DispatchQueue.main.asyncAfter(deadline:.now()+4){ [weak self] in self?.close(id) }
            }
        }
        expiry=Timer.scheduledTimer(withTimeInterval:15*60,repeats:false){ [weak self] _ in
            Task { @MainActor in self?.end("Wi‑Fi受付を終了しました。再度オンにできます。") }
        }
        listener.start(queue:.main)
    }
    func end(_ caption:String="Wi‑Fi受付は停止中") {
        expiry?.invalidate();expiry=nil
        listener.cancel()
        for c in sockets.values {c.cancel()}
        sockets.removeAll()
        status?(caption)
    }
    private func close(_ id:UUID){sockets.removeValue(forKey:id)?.cancel()}
    private func receive(_ id:UUID,_ buffer:Data) {
        guard let c=sockets[id] else{return}
        c.receive(minimumIncompleteLength:1,maximumLength:4096){ [weak self] data,_,done,error in
            Task { @MainActor in
                guard let self,self.sockets[id] != nil else{return}
                if error != nil {self.close(id);return}
                var next=buffer; if let data{next.append(data)}
                if next.count>8192 {self.respond(id,413,"入力が長すぎます。");return}
                if self.handle(id,next) {return}
                if done {self.close(id);return}
                self.receive(id,next)
            }
        }
    }
    private func handle(_ id:UUID,_ data:Data)->Bool {
        guard let end=data.range(of:Data([13,10,13,10])) else{return false}
        func reject(_ code:Int,_ msg:String)->Bool {respond(id,code,msg);return true}
        guard end.lowerBound<=4096,let raw=String(data:data[..<end.lowerBound],encoding:.utf8) else{return reject(400,"リクエストを読めません。")}
        let parts=raw.components(separatedBy:"\r\n")
        let request=parts[0].split(separator:" ")
        guard request.count==3,request[2]=="HTTP/1.1" else{return reject(400,"リクエストを読めません。")}
        var h:[String:String]=[:]
        for next in parts.dropFirst(){
            guard let split=next.firstIndex(of:":") else{return reject(400,"リクエストを読めません。")}
            let k=next[..<split].lowercased()
            if h[k] != nil {return reject(400,"リクエストを読めません。")}
            h[k]=next[next.index(after:split)...].trimmingCharacters(in:.whitespaces)
        }
        guard let address,let port=listener.port?.rawValue,h["host"]=="\(host):\(port)",
              h["transfer-encoding"]==nil else{return reject(400,"このアドレスを開き直してください。")}
        if request[0]=="GET",request[1]=="/" {respond(id,200,Self.page,html:true);return true}
        guard request[0]=="POST",request[1]=="/say" else{return reject(404,"ページがありません。")}
        guard h["origin"]==nil||h["origin"]==address,
              h["sec-fetch-site"]==nil||h["sec-fetch-site"]=="same-origin" else{return reject(403,"この画面から送信してください。")}
        guard bad<8 else{return reject(429,"MacでWi‑Fi受付を入れ直してください。")}
        guard h["x-deskrobot-code"]==pin else{bad+=1;return reject(403,"Macに表示中の接続コードを確認してください。")}
        guard h["content-type"]?.lowercased()=="application/json",let size=h["content-length"].flatMap(Int.init),
              (1...2048).contains(size) else{return reject(400,"入力を確認してください。")}
        let body=data[end.upperBound...]
        guard body.count>=size else{return false}
        struct Prompt:Decodable {let text:String}
        guard body.count==size,let obj=try? JSONDecoder().decode(Prompt.self,from:Data(body)) else{return reject(400,"入力を確認してください。")}
        let text=obj.text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=400 else{return reject(400,"1〜400文字で入力してください。")}
        return accepted(text) ? reject(202,"ロボに届きました。Macから返事が流れます。") : reject(409,"ロボが返事中です。終わってから送ってください。")
    }
    private func respond(_ id:UUID,_ code:Int,_ body:String,html:Bool=false) {
        guard let c=sockets[id] else{return}
        let type=html ? "text/html":"text/plain"
        let reason=[200:"OK",202:"Accepted",400:"Bad Request",403:"Forbidden",404:"Not Found",409:"Conflict",413:"Content Too Large",429:"Too Many Requests"][code] ?? "Error"
        let head="HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'none'\r\n\r\n"
        c.send(content:Data((head+body).utf8),completion:.contentProcessed{ [weak self] _ in
            Task { @MainActor in self?.close(id) }
        })
    }
    private static let page="""
<!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ピコとお話し</title>
<style>body{margin:0;background:#0b1419;color:#e6f2f5;font:17px ui-monospace,monospace}main{max-width:34rem;margin:auto;padding:2rem 1.1rem}h1{font-size:2.1rem;margin:.1rem 0 .7rem}form{display:grid;gap:.6rem;margin-top:1.5rem}label{font-weight:650}input,textarea,button{box-sizing:border-box;width:100%;font:inherit;padding:.7rem;border-radius:.55rem;border:1px solid #49626a;background:#15252c;color:inherit}textarea{resize:vertical;min-height:6rem}button{min-height:48px;background:#61ecb6;color:#0b241b}button:disabled{opacity:.55}small{color:#9ab6bd}</style>
<main><h1>ピコとお話し</h1><p>文字を送ると、Macからロボの声が流れます。</p><form id="send"><label for="code">Macに出ている接続コード</label><input id="code" required pattern="[0-9]{6}" maxlength="6" inputmode="numeric" autocomplete="off"><label for="msg">ロボに話すこと</label><textarea id="msg" required maxlength="400" placeholder="こんにちは"></textarea><button id="go">ロボに送る</button></form><p id="state" role="status"></p><small>自宅など信頼できるWi‑Fiで使う試作です。ブラウザ側に会話履歴は保存しません。</small></main>
<script>const f=document.querySelector('#send'),c=document.querySelector('#code'),m=document.querySelector('#msg'),b=document.querySelector('#go'),s=document.querySelector('#state');f.addEventListener('submit',async e=>{e.preventDefault();b.disabled=true;s.textContent='送信中…';try{const r=await fetch('/say',{method:'POST',headers:{'Content-Type':'application/json','X-DeskRobot-Code':c.value},body:JSON.stringify({text:m.value})});s.textContent=await r.text();if(r.ok)m.value='';}catch{s.textContent='接続できません。MacのWi‑Fi受付と同じWi‑Fiを確認してください。';}finally{b.disabled=false;}});</script>
"""
}
