import SwiftUI
import CoreBluetooth
import MeterCore

final class BluetoothList: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var devices = [UUID: CBPeripheral]()
    @Published private(set) var message = "在仪表「设置 → 其他」中开启蓝牙，然后搜索。"
    weak var connection: BluetoothLink?
    private(set) var central: CBCentralManager?
    private var searching = false
    private var timeout: DispatchWorkItem?

    func search() {
        devices.removeAll()
        searching = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else if let central { centralManagerDidUpdateState(central) }
    }
    func stop() {
        timeout?.cancel()
        if central?.isScanning == true { central?.stopScan() }
        searching = false
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            message = central.state == .unauthorized ? "请在系统隐私设置中允许蓝牙访问。" : "等待蓝牙可用…"
            connection?.finish("蓝牙不可用")
            return
        }
        guard searching else { return }
        message = "搜索附近的 C2…"
        central.scanForPeripherals(withServices: nil)
        timeout?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.stop()
            self?.message = "搜索完成。若未发现仪表，请断开手机端连接再试。"
        }
        timeout = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: task)
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String:Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "").uppercased()
        if name.contains("C2") || name.hasPrefix("BLE03") || name.hasPrefix("ATK") {
            devices[peripheral.identifier] = peripheral
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard connection?.peer == peripheral else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.delegate = connection
        peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if connection?.peer == peripheral { connection?.finish("无法连接蓝牙仪表") }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if connection?.peer == peripheral { connection?.finish("蓝牙连接已断开") }
    }
}

// All CoreBluetooth callbacks and link requests run on the main queue.
final class BluetoothLink: NSObject, MeterTransport, CBPeripheralDelegate {
    let label = "蓝牙"
    let supportsScan = false
    let peer: CBPeripheral
    private let list: BluetoothList
    private var output: AsyncStream<MeterEvent>.Continuation?
    private var writer: CBCharacteristic?
    private var reader: CBCharacteristic?
    private var decoder = BluetoothFrames()
    private var waiting = BluetoothFrames.Query.register
    private var lastReply = 0.0
    private var lastSent = 0.0
    private var timer: Timer?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(_ peer: CBPeripheral, list: BluetoothList) { self.peer = peer; self.list = list }
    func requestConfirmedScan() {}
    func disconnect() { finish("蓝牙连接已断开") }
    func open() -> AsyncStream<MeterEvent> {
        AsyncStream { sink in
            output = sink
            guard let central = list.central, central.state == .poweredOn else { finish("请先启用蓝牙"); return }
            list.stop()
            list.connection = self
            lastReply = now
            central.connect(peer)
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self else { return }
                if now - lastReply > 8 { finish("蓝牙响应超时，请重新搜索。"); return }
                if reader?.isNotifying == true && (lastSent == 0 || now - lastSent > 1) { send(waiting) }
            }
        }
    }
    func finish(_ message: String) {
        guard let sink = output else { return }
        timer?.invalidate()
        peer.delegate = nil
        list.connection = nil
        if list.central?.state == .poweredOn { list.central?.cancelPeripheralConnection(peer) }
        output = nil
        sink.yield(.closed(message))
        sink.finish()
    }
    private func send(_ query: BluetoothFrames.Query) {
        guard let writer, output != nil else { return }
        let mode: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        if mode == .withoutResponse && !peer.canSendWriteWithoutResponse { return }
        waiting = query
        lastSent = now
        peer.writeValue(query.packet, for: writer, type: mode)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] where service.isPrimary {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard reader == nil, let chars = service.characteristics,
              let rx = chars.first(where: { !$0.properties.intersection([.notify,.indicate]).isEmpty }),
              let tx = chars.first(where: { !$0.properties.intersection([.write,.writeWithoutResponse]).isEmpty })
        else { return }
        reader = rx; writer = tx
        peer.setNotifyValue(true, for: rx)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard reader == characteristic, let data = characteristic.value, error == nil else { return }
        for (command, p) in decoder.receive(data) where command == waiting {
            lastReply = now
            switch command {
            case .register:
                guard p.starts(with: [10,3]) else { finish("蓝牙设备不是 C2"); return }
                send(.version)
            case .version:
                guard p.count >= 15 else { finish("蓝牙版本回复不完整"); return }
                let model = String(decoding: p.dropFirst(14).prefix(while: { $0 != 0 }), as: UTF8.self)
                output?.yield(.identity(model.isEmpty ? "ATK-C2" : model, ""))
                send(.reading)
            case .reading:
                guard let s = BluetoothFrames.latest(p, at: now) else { finish("不支持的蓝牙数据格式"); return }
                let text = p.prefix(54).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.joined(separator: " · ")
                output?.yield(.passive(text.isEmpty ? "未识别" : text))
                output?.yield(.sample(s))
                lastSent = 0
            }
        }
    }
}

struct DevicesPanel: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @ObservedObject var list: BluetoothList
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang["设备管理"]).font(.headline)
            HStack {
                Text(lang.text("当前连接   %@   %@  %@", lang[m.link?.label ?? "无"], m.name, m.firmware))
                Spacer()
                if m.link != nil {
                    Button(lang["断开"]) { m.disconnect() }.disabled(!m.idle)
                }
            }.panel(8)
            Text(lang["切换前请停止录制和检测，再断开当前设备。"]).foregroundStyle(Color.muted)
            HStack {
                Button(lang["连接 USB"]) { m.connect(); dismiss() }
                Button(lang["搜索蓝牙…"]) { list.search() }
                Spacer()
                Text(lang["蓝牙只读 · 按回复速度采集"]).foregroundStyle(Color.navy)
            }.disabled(m.link != nil)
            Text(lang[list.message])
            ScrollView {
                ForEach(list.devices.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    if let peer = list.devices[id] {
                        HStack {
                            Text(peer.name ?? "C2").bold()
                            Text(String(id.uuidString.suffix(6))).foregroundStyle(Color.muted)
                            Spacer()
                            Button(lang["连接蓝牙"]) { m.connect(using: BluetoothLink(peer, list: list)); dismiss() }
                                .disabled(m.link != nil)
                        }.panel(6)
                    }
                }
            }.frame(height: 140)
            HStack { Spacer(); Button(lang["关闭"]) { dismiss() } }
        }.padding(16).frame(width: 580).background(Color.chrome).onDisappear { list.stop() }
    }
}
