import Combine
import CoreBluetooth
import Foundation

final class GodoxLink: NSObject, ObservableObject {
    struct Device: Identifiable {
        let id: UUID
        let name: String
        let rssi: Int
    }

    @Published private(set) var devices: [Device] = []
    @Published private(set) var ready = false
    @Published private(set) var busy = false
    @Published private(set) var message = "X3Pro 未连接"

    private enum Stage { case idle, discovering, subscribing, authenticating, waitingToSync, syncing, ready }
    private let worker = DispatchQueue(label: "camera.godox.bluetooth", qos: .userInitiated)
    private let authService = CBUUID(string: "FFF0")
    private let commandID = CBUUID(string: "FFF1")
    private let authReplyID = CBUUID(string: "FFF4")
    private let controlService = CBUUID(string: "FEC0")
    private let controlWriteID = CBUUID(string: "FEC7")
    private let controlReplyID = CBUUID(string: "FEC8")
    private var central: CBCentralManager?
    private var active: CBPeripheral?
    private var stage = Stage.idle
    private var discovery: [UUID: (CBPeripheral, Device)] = [:]
    private var scanID: UUID?
    private var attempt = UUID()
    private var pendingScan = false
    private var pin: String?
    private var command: CBCharacteristic?
    private var controlWrite: CBCharacteristic?
    private var controlReply: CBCharacteristic?
    private var remainingServices = Set<CBUUID>()
    private var remainingSubscriptions = Set<CBUUID>()
    private var flashToken: UUID?
    private var heartbeatDue = false
    private var heartbeatInFlight = false
    private var heartbeatToken: UUID?
    private var commandInFlight = false

    func scan() {
        worker.async {
            self.pendingScan = true
            if self.central == nil {
                self.publish("正在准备蓝牙…", busy: true)
                self.central = CBCentralManager(delegate: self, queue: self.worker)
            } else {
                self.scanIfPossible()
            }
        }
    }

    private func scanIfPossible() {
        guard pendingScan, let central else { return }
        switch central.state {
        case .unknown, .resetting:
            return
        case .poweredOn:
            pendingScan = false
            reset()
            discovery.removeAll()
            publishDevices()
            let id = UUID()
            scanID = id
            central.scanForPeripherals(withServices: nil, options: nil)
            publish("正在扫描 X3Pro…", busy: true)
            worker.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self, self.scanID == id else { return }
                self.scanID = nil
                self.central?.stopScan()
                self.publish(self.discovery.isEmpty ? "未发现 X3Pro，请确认引闪器已打开蓝牙" : "选择引闪器以连接")
            }
        case .unauthorized:
            pendingScan = false
            publish("请在 iOS 设置中允许本应用使用蓝牙")
        case .unsupported:
            pendingScan = false
            publish("此设备无法使用蓝牙引闪")
        default:
            pendingScan = false
            publish("请先打开 iPhone 蓝牙")
        }
    }

    func connect(deviceID: UUID, pin: String) {
        worker.async {
            guard GodoxProtocol.validPIN(pin), self.central?.state == .poweredOn,
                  let peripheral = self.discovery[deviceID]?.0 else {
                self.publish("请选择扫描到的设备并输入六位数字密码")
                return
            }
            self.reset()
            let id = self.attempt
            self.active = peripheral
            self.pin = pin
            self.stage = .discovering
            peripheral.delegate = self
            self.publish("正在连接并验证设备密码…", busy: true)
            self.central?.connect(peripheral, options: nil)
            self.worker.asyncAfter(deadline: .now() + 13) { [weak self] in
                guard let self, self.attempt == id, self.stage != .ready else { return }
                self.fail("连接或认证超时，请核对密码并退出已连接引闪器的 App")
            }
        }
    }

    func disconnect() { worker.async { self.fail("X3Pro 未连接") } }

    func testFlash() {
        worker.async {
            let sent = self.flashToken == nil && self.sendFlash()
            self.publish(sent ? "试闪命令已提交，请观察灯具" : "未能提交试闪，请检查连接", ready: self.stage == .ready)
        }
    }

    func scheduleFlash(token: UUID, requestTime: DispatchTime, plan: FlashTiming.Plan, result: @escaping (String) -> Void) {
        let deadline = requestTime + plan.dispatchAfter
        let expiry = requestTime + plan.latestDispatch
        worker.async {
            guard self.stage == .ready, self.flashToken == nil else {
                result("X3Pro 未就绪，本张仅保存 DNG")
                return
            }
            self.flashToken = token
            self.worker.asyncAfter(deadline: deadline) {
                guard self.flashToken == token else { return }
                let inTime = DispatchTime.now() <= expiry
                let sent = inTime && self.sendFlash()
                self.flashToken = nil
                self.respondHeartbeat()
                result(sent ? "引闪命令已提交，请以 DNG 确认出光" : "引闪未提交，请检查连接或放慢快门")
            }
        }
    }

    func cancelFlash(_ token: UUID) {
        worker.async {
            if self.flashToken == token {
                self.flashToken = nil
                self.respondHeartbeat()
            }
        }
    }

    private func sendFlash() -> Bool {
        guard stage == .ready, !heartbeatInFlight else { return false }
        return writeCommand(GodoxProtocol.fire(now: GodoxProtocol.milliseconds()))
    }

    private func writeCommand(_ data: Data) -> Bool {
        guard let command, !commandInFlight else { return false }
        let accepted = write(data, to: command, preferResponse: false)
        if accepted && !command.properties.contains(.writeWithoutResponse) { commandInFlight = true }
        return accepted
    }

    private func write(_ data: Data, to characteristic: CBCharacteristic, preferResponse: Bool) -> Bool {
        guard let active, active.state == .connected else { return false }
        let properties = characteristic.properties
        if properties.contains(.write), preferResponse || !properties.contains(.writeWithoutResponse) {
            guard data.count <= active.maximumWriteValueLength(for: .withResponse) else { return false }
            active.writeValue(data, for: characteristic, type: .withResponse)
        } else {
            guard properties.contains(.writeWithoutResponse), active.canSendWriteWithoutResponse,
                  data.count <= active.maximumWriteValueLength(for: .withoutResponse) else { return false }
            active.writeValue(data, for: characteristic, type: .withoutResponse)
        }
        return true
    }

    private func respondHeartbeat() {
        guard stage == .ready, flashToken == nil, !commandInFlight, heartbeatDue, !heartbeatInFlight,
              let controlWrite else { return }
        guard write(Data([0xf0, 0xe0]), to: controlWrite, preferResponse: true) else { return }
        heartbeatDue = false
        if controlWrite.properties.contains(.write) {
            heartbeatInFlight = true
            let token = UUID()
            heartbeatToken = token
            after(5) { if self.heartbeatToken == token { self.fail("X3Pro 心跳超时") } }
        }
    }

    private func authenticate() {
        guard stage == .subscribing, let pin,
              let packet = GodoxProtocol.challenge(pin: pin, now: GodoxProtocol.milliseconds(), nonce: Int.random(in: 1...98)) else { return }
        stage = .authenticating
        guard writeCommand(packet) else { return fail("无法提交验证请求，请重新连接") }
    }

    private func startSync() {
        guard stage == .waitingToSync, !commandInFlight else { return }
        stage = .syncing
        guard writeCommand(GodoxProtocol.sync(now: GodoxProtocol.milliseconds())) else {
            return fail("引闪器时钟同步失败")
        }
        if !commandInFlight { waitForSyncProcessing() }
    }

    private func waitForSyncProcessing() {
        after(0.5) {
            guard self.stage == .syncing, !self.commandInFlight else { return }
            self.stage = .ready
            self.publish("X3Pro 已连接", ready: true)
            self.respondHeartbeat()
        }
    }

    private func after(_ delay: Double, perform: @escaping () -> Void) {
        let id = attempt
        worker.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self?.attempt == id else { return }
            perform()
        }
    }

    private func reset() {
        central?.stopScan()
        scanID = nil
        if let old = active { central?.cancelPeripheralConnection(old) }
        active = nil
        stage = .idle
        attempt = UUID()
        pin = nil
        command = nil
        controlWrite = nil
        controlReply = nil
        remainingServices.removeAll()
        remainingSubscriptions.removeAll()
        flashToken = nil
        heartbeatDue = false
        heartbeatInFlight = false
        heartbeatToken = nil
        commandInFlight = false
    }

    private func fail(_ message: String) {
        pendingScan = false
        reset()
        publish(message)
    }

    private func publish(_ message: String, ready: Bool = false, busy: Bool = false) {
        DispatchQueue.main.async {
            self.message = message
            self.ready = ready
            self.busy = busy
        }
    }

    private func publishDevices() {
        let devices = discovery.values.map { $0.1 }.sorted { $0.rssi > $1.rssi }
        DispatchQueue.main.async { self.devices = devices }
    }
}

extension GodoxLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if pendingScan { scanIfPossible() }
        else if central.state != .poweredOn, active != nil { fail("蓝牙连接已断开") }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanID != nil else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard name.lowercased().filter({ $0.isLetter || $0.isNumber }).contains("x3pro") || services.contains(authService) else { return }
        let item = Device(id: peripheral.identifier, name: name.isEmpty ? "X3Pro" : name, rssi: RSSI.intValue)
        discovery[item.id] = (peripheral, item)
        publishDevices()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === active, stage == .discovering else { return }
        peripheral.discoverServices([authService, controlService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === active { fail("无法连接 X3Pro") }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === active { fail("X3Pro 已断开") }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === active, stage == .discovering else { return }
        let services = peripheral.services ?? []
        guard error == nil, services.contains(where: { $0.uuid == authService }) else { return fail("设备未提供 X3Pro 蓝牙服务") }
        remainingServices = Set(services.map(\.uuid))
        for service in services {
            peripheral.discoverCharacteristics(service.uuid == authService ? [commandID, authReplyID] : [controlWriteID, controlReplyID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === active, stage == .discovering else { return }
        if error != nil, service.uuid == authService { return fail("无法读取 X3Pro 蓝牙特征") }
        let entries = service.characteristics ?? []
        if service.uuid == authService { command = entries.first { $0.uuid == commandID } }
        if service.uuid == controlService {
            controlWrite = entries.first { $0.uuid == controlWriteID }
            controlReply = entries.first { $0.uuid == controlReplyID }
        }
        remainingServices.remove(service.uuid)
        guard remainingServices.isEmpty else { return }
        guard let command, command.properties.contains(.write) || command.properties.contains(.writeWithoutResponse),
              let reply = peripheral.services?.first(where: { $0.uuid == authService })?
                .characteristics?.first(where: { $0.uuid == authReplyID }) else { return fail("设备缺少 X3Pro 验证通道") }
        var subscriptions = [reply]
        if controlWrite != nil, let controlReply { subscriptions.append(controlReply) }
        stage = .subscribing
        remainingSubscriptions = Set(subscriptions.map(\.uuid))
        for item in subscriptions { peripheral.setNotifyValue(true, for: item) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === active, stage == .subscribing else { return }
        guard error == nil, characteristic.isNotifying else { return fail("X3Pro 蓝牙通知订阅失败") }
        remainingSubscriptions.remove(characteristic.uuid)
        if remainingSubscriptions.isEmpty { after(0.15, perform: authenticate) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === active, error == nil, let data = characteristic.value else { return }
        if characteristic.uuid == authReplyID, stage == .authenticating,
           GodoxProtocol.accepts(data, now: GodoxProtocol.milliseconds()) {
            pin = nil
            stage = .waitingToSync
            after(0.18, perform: startSync)
        } else if characteristic.uuid == controlReplyID, data.count == 6, data.starts(with: [0xf0, 0xe0]) {
            heartbeatDue = true
            respondHeartbeat()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === active else { return }
        guard error == nil else { return fail("X3Pro 蓝牙写入失败") }
        if characteristic.uuid == commandID {
            commandInFlight = false
            if stage == .waitingToSync { after(0.18, perform: startSync) }
            else if stage == .syncing { waitForSyncProcessing() }
        }
        if characteristic.uuid == controlWriteID {
            heartbeatInFlight = false
            heartbeatToken = nil
        }
        respondHeartbeat()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if peripheral === active { respondHeartbeat() }
    }
}
