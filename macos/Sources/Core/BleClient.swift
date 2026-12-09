import CoreBluetooth
import Foundation

// Core Bluetooth delegates, requests and callbacks all run on the main queue.
final class BleClient: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Status: Equatable {
        case stopped, waiting, unavailable, poweredOff, permissionDenied
        case scanning, connecting, authenticating, ready, retrying, authFailed, invalidToken

        var label: String {
            switch self {
            case .stopped, .waiting: return "等待蓝牙"
            case .unavailable: return "蓝牙不可用"
            case .poweredOff: return "蓝牙已关闭"
            case .permissionDenied: return "未授权蓝牙访问"
            case .scanning: return "正在搜索显示器"
            case .connecting: return "正在连接显示器"
            case .authenticating: return "正在验证 Token"
            case .ready: return "蓝牙已连接"
            case .retrying: return "等待蓝牙重连"
            case .authFailed: return "蓝牙 Token 验证失败"
            case .invalidToken: return "蓝牙 Token 格式无效"
            }
        }
    }

    private final class Request {
        let command: BleProtocol.CommandName
        let data: Data
        let completion: (BleProtocol.Response?) -> Void
        var sent = 0
        var awaitingWrite = false
        var response: BleProtocol.Response?

        init(command: BleProtocol.CommandName, data: Data, completion: @escaping (BleProtocol.Response?) -> Void) {
            self.command = command
            self.data = data
            self.completion = completion
        }
    }

    private let serviceUUID = CBUUID(string: BleProtocol.serviceUUID)
    private let commandUUID = CBUUID(string: BleProtocol.commandUUID)
    private let responseUUID = CBUUID(string: BleProtocol.responseUUID)
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var command: CBCharacteristic?
    private var response: CBCharacteristic?
    private var auth: Data?
    private var preferredID: UUID?
    private var triedPreferred = false
    private var connectingToPreferred = false
    private var retryDelay: TimeInterval = 1
    private var timer: DispatchWorkItem?
    private var pending: [Request] = []
    private var inFlight: Request?
    private var lines = BleProtocol.LineBuffer()
    private var status: Status = .stopped {
        didSet {
            if status != oldValue { onStatus?(status) }
        }
    }

    var onStatus: ((Status) -> Void)?
    var onRememberPeripheral: ((UUID) -> Void)?
    var onState: ((BleProtocol.Response) -> Void)?

    func start(token: String, preferredID: UUID?) {
        stop()
        guard let data = try? BleProtocol.Command.auth(token).encode() else {
            status = .invalidToken
            return
        }
        auth = data
        self.preferredID = preferredID
        retryDelay = 1
        status = .waiting
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    func stop() {
        auth = nil
        status = .stopped
        closeConnection()
    }

    func send(_ command: BleProtocol.Command, completion: @escaping (BleProtocol.Response?) -> Void) {
        guard status == .ready, command.name != .auth,
              let data = try? command.encode() else {
            completion(nil)
            return
        }
        pending.append(Request(command: command.name, data: data, completion: completion))
        sendNext()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard auth != nil else { return }
        switch central.state {
        case .poweredOn:
            switch status {
            case .scanning, .connecting, .authenticating, .ready, .retrying, .authFailed:
                return
            default:
                triedPreferred = false
                discover()
            }
        case .poweredOff: suspend(.poweredOff)
        case .unauthorized: suspend(.permissionDenied)
        case .unsupported: suspend(.unavailable)
        default: suspend(.waiting)
        }
    }

    private func suspend(_ status: Status) {
        self.status = status
        closeConnection()
    }

    private func discover() {
        guard auth != nil, let central, central.state == .poweredOn else { return }
        if !triedPreferred, let preferredID {
            triedPreferred = true
            if let remembered = central.retrievePeripherals(withIdentifiers: [preferredID]).first,
               remembered.state != .disconnecting {
                connect(remembered, preferred: true)
                return
            }
        }
        status = .scanning
        central.scanForPeripherals(withServices: [serviceUUID])
        after(10) { [weak self] in self?.recover() }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        guard status == .scanning, peripheral.state != .disconnecting else { return }
        connect(peripheral, preferred: false)
    }

    private func connect(_ peripheral: CBPeripheral, preferred: Bool) {
        central?.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        connectingToPreferred = preferred
        status = .connecting
        after(8) { [weak self] in self?.recover() }
        if peripheral.state == .connected {
            peripheral.discoverServices([serviceUUID])
        } else {
            central?.connect(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral, status == .connecting else { return }
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { recover() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if self.peripheral === peripheral { recover() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral, status == .connecting else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            recover()
            return
        }
        peripheral.discoverCharacteristics([commandUUID, responseUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, status == .connecting, service.uuid == serviceUUID else { return }
        guard error == nil,
              let command = service.characteristics?.first(where: { $0.uuid == commandUUID }),
              command.properties.contains(.write),
              let response = service.characteristics?.first(where: { $0.uuid == responseUUID }),
              response.properties.contains(.notify) else {
            recover()
            return
        }
        self.command = command
        self.response = response
        peripheral.setNotifyValue(true, for: response)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === response else { return }
        guard error == nil, characteristic.isNotifying else {
            recover()
            return
        }
        guard let auth, status == .connecting else { return }
        status = .authenticating
        pending.append(Request(command: .auth, data: auth) { [weak self] result in
            guard let self, let result, self.status == .authenticating else { return }
            guard result.ok else {
                self.suspend(.authFailed)
                return
            }
            self.retryDelay = 1
            self.connectingToPreferred = false
            self.preferredID = peripheral.identifier
            self.onRememberPeripheral?(peripheral.identifier)
            self.status = .ready
        })
        sendNext()
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if self.peripheral === peripheral, invalidatedServices.contains(where: { $0.uuid == serviceUUID }) {
            recover()
        }
    }

    private func sendNext() {
        guard inFlight == nil, !pending.isEmpty else { return }
        inFlight = pending.removeFirst()
        after(5) { [weak self] in self?.recover() }
        writeNextChunk()
    }

    private func writeNextChunk() {
        guard let peripheral, let command, let request = inFlight else { return }
        if request.sent == request.data.count {
            completeRequestIfReady()
            return
        }
        // The no-response length is bounded by ATT MTU, so the with-response write avoids prepared writes.
        let chunkSize = min(
            peripheral.maximumWriteValueLength(for: .withoutResponse),
            peripheral.maximumWriteValueLength(for: .withResponse)
        )
        guard chunkSize > 0 else {
            recover()
            return
        }
        let end = min(request.sent + chunkSize, request.data.count)
        let chunk = request.data.subdata(in: request.sent..<end)
        request.sent = end
        request.awaitingWrite = true
        peripheral.writeValue(chunk, for: command, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === command, let request = inFlight else { return }
        guard error == nil else {
            recover()
            return
        }
        request.awaitingWrite = false
        writeNextChunk()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === response else { return }
        guard error == nil, let value = characteristic.value else {
            recover()
            return
        }
        do {
            for line in try lines.append(value) {
                let update = try BleProtocol.Response.decode(line)
                if let request = inFlight, request.command == update.cmd, request.response == nil {
                    request.response = update
                    completeRequestIfReady()
                } else if status == .ready, update.cmd == .state, update.ok {
                    onState?(update)
                }
            }
        } catch {
            recover()
        }
    }

    private func completeRequestIfReady() {
        guard let request = inFlight, let response = request.response,
              request.sent == request.data.count, !request.awaitingWrite else { return }
        timer?.cancel()
        inFlight = nil
        request.completion(response)
        sendNext()
    }

    private func after(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
        timer?.cancel()
        let work = DispatchWorkItem(block: action)
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func recover() {
        let tryScanNow = connectingToPreferred
        if status == .ready { triedPreferred = false }
        suspend(.retrying)
        if tryScanNow {
            discover()
        } else {
            after(retryDelay) { [weak self] in self?.discover() }
            retryDelay = min(retryDelay * 2, 30)
        }
    }

    private func closeConnection() {
        timer?.cancel()
        timer = nil
        central?.stopScan()
        if let peripheral {
            peripheral.delegate = nil
            self.peripheral = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        command = nil
        response = nil
        connectingToPreferred = false
        lines = BleProtocol.LineBuffer()

        let abandoned = [inFlight].compactMap { $0 } + pending
        inFlight = nil
        pending.removeAll()
        for request in abandoned { request.completion(nil) }
    }
}
