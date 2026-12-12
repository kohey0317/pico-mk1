import Cocoa
import CoreBluetooth

struct RobotFrame {
    static func encode(_ mode:UInt8,_ mouth:UInt8) -> Data? {
        guard [73,76,84,83].contains(mode), mouth<=5, mode==83 || mouth==0 else { return nil }
        return Data([mode,mouth])
    }
}

@MainActor final class BluetoothLink:NSObject,@preconcurrency CBCentralManagerDelegate,@preconcurrency CBPeripheralDelegate {
    private let service=CBUUID(string:"1dc35d95-f519-4d3d-aa10-d743e1d615b1")
    private let command=CBUUID(string:"1dc35d95-f519-4d3d-aa10-d743e1d615b2")
    private var manager:CBCentralManager?
    private var items:[UUID:(String,CBPeripheral)]=[:]
    private var selected:CBPeripheral?, characteristic:CBCharacteristic?
    private var inflight:Data?, latest:Data?, acknowledged:Data?, lastSent=0.0
    private var deadline=0.0
    private var wantsScan=false
    private(set) var ready=false
    private(set) var status="Bluetooth未接続"
    var onChange: (() -> Void)?
    var found:[(id:UUID,name:String)] { items.map {($0.key,$0.value.0)}.sorted { $0.name<$1.name } }

    func scan() {
        close();items.removeAll()
        wantsScan=true
        if manager==nil { manager=CBCentralManager(delegate:self,queue:nil,options:[CBCentralManagerOptionShowPowerAlertKey:false]) }
        guard let manager else { return }
        centralManagerDidUpdateState(manager)
    }
    func choose(_ id:UUID) {
        guard let (_,p)=items[id], let manager,manager.state == .poweredOn else { return }
        manager.stopScan();wantsScan=false
        selected=p; p.delegate=self;deadline=ProcessInfo.processInfo.systemUptime+90
        note("接続中。初回はロボの画面に出る番号をMacに入力。")
        manager.connect(p)
    }
    func close() {
        wantsScan=false;manager?.stopScan()
        if let selected { manager?.cancelPeripheralConnection(selected) }
        selected=nil;characteristic=nil;latest=nil;inflight=nil;acknowledged=nil
        deadline=0;ready=false;note("Bluetooth未接続")
    }
    private func note(_ text:String) { status=text;onChange?() }

    func centralManagerDidUpdateState(_ c:CBCentralManager) {
        switch c.state {
        case .poweredOn:
            if wantsScan {
                c.scanForPeripherals(withServices:[service]);deadline=ProcessInfo.processInfo.systemUptime+20
                note("ロボを探しています。見つかったら一覧から選択。")
            }
        case .poweredOff: close();note("Bluetoothがオフです。Macでオンにしてください。")
        case .unauthorized: close();note("MacでBluetoothをこのアプリに許可してください。")
        case .unsupported: close();note("このMacではBluetoothを利用できません。")
        default: note("Bluetoothを準備しています…")
        }
    }
    func centralManager(_ c:CBCentralManager,didDiscover p:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        guard wantsScan,let n=(advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name),n.hasPrefix("DeskRobot-") else { return }
        items[p.identifier]=(n,p);note("見つかったロボを一覧から選んでください。")
    }
    func centralManager(_ c:CBCentralManager,didConnect p:CBPeripheral) {
        guard p.identifier==selected?.identifier else { c.cancelPeripheralConnection(p);return }
        p.discoverServices([service])
    }
    func centralManager(_ c:CBCentralManager,didFailToConnect p:CBPeripheral,error:Error?) {
        if p.identifier==selected?.identifier { close();note("接続できません。検索からやり直してください。") }
    }
    func centralManager(_ c:CBCentralManager,didDisconnectPeripheral p:CBPeripheral,error:Error?) {
        if p.identifier==selected?.identifier { close();note("Bluetoothが切れました。ロボは通常顔に戻ります。") }
    }
    func peripheral(_ p:CBPeripheral,didDiscoverServices error:Error?) {
        guard p.identifier==selected?.identifier else { return }
        guard error==nil,let s=p.services?.first(where:{$0.uuid==service}) else { close();note("対応するロボではありません。");return }
        p.discoverCharacteristics([command],for:s)
    }
    func peripheral(_ p:CBPeripheral,didDiscoverCharacteristicsFor s:CBService,error:Error?) {
        guard p.identifier==selected?.identifier else { return }
        guard error==nil,let ch=s.characteristics?.first(where:{$0.uuid==command && $0.properties.contains(.write)}) else { close();note("対応するロボではありません。");return }
        characteristic=ch; latest=RobotFrame.encode(73,0);flush()
    }
    func peripheral(_ p:CBPeripheral,didWriteValueFor ch:CBCharacteristic,error:Error?) {
        guard p.identifier==selected?.identifier,ch.uuid==command else { return }
        if let error {
            if !ready {
                let problem=error as NSError
                inflight=nil;lastSent=ProcessInfo.processInfo.systemUptime
                if problem.domain==CBATTErrorDomain,[5,15].contains(problem.code) { return }
            }
            close();note("認証または送信が通りませんでした。接続し直してください。");return
        }
        acknowledged=inflight;inflight=nil
        if !ready {
            ready=true;deadline=0;note("Bluetooth接続済み：\(p.name ?? "DeskRobot")")
        }
        if latest != acknowledged { flush() }
    }
    func send(_ mode:String,_ mouth:UInt8) {
        guard let m=mode.utf8.first,let packet=RobotFrame.encode(m,m==83 ? mouth : 0) else {return}
        latest=packet;flush()
    }
    func tick() {
        let now=ProcessInfo.processInfo.systemUptime
        if deadline>0 && now>=deadline {
            if wantsScan { wantsScan=false;manager?.stopScan();deadline=0;note(items.isEmpty ? "ロボが見つかりません。電源を確認してください。" : "検索終了。見つかったロボを選べます。") }
            else { close();note("接続がタイムアウトしました。") }
        }
        flush()
    }
    private func flush() {
        guard inflight==nil,let p=selected,p.state == .connected,let characteristic,let latest else { return }
        let now=ProcessInfo.processInfo.systemUptime
        let interval=ready ? (latest==acknowledged ? 0.13 : 0.018) : 1.0
        guard now-lastSent>=interval else { return }
        lastSent=now;inflight=latest
        p.writeValue(latest, for:characteristic, type:.withResponse)
    }
}
