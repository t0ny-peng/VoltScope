import Foundation
import CUSB

public final class C2USB: MeterTransport {
    public let label = "USB"
    public let supportsScan = true
    private let lock = NSLock()
    private var stopped = false
    public let sampleRates = SampleRate.allCases
    private var captureRequest: Bool?
    public func capture(_ enabled: Bool) { lock.withLock { captureRequest = enabled } }
    private var requestedRate: SampleRate?
    public func setRate(_ rate: SampleRate) {
        lock.withLock { if !stopped { requestedRate = rate } }
    }
    private enum ArchiveRequest { case list, load(OfflineSlot) }
    private var archiveRequest: ArchiveRequest?
    public func readOffline(_ slot: OfflineSlot?) {
        lock.withLock { archiveRequest = slot.map(ArchiveRequest.load) ?? .list }
    }
    private var pending: (time: Double, target: FixedPD?)?
    public func requestConfirmedPD(_ target: FixedPD) {
        lock.withLock { if !stopped && pending == nil { pending = (now,target) } }
    }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    public init() {}
    public func open() -> AsyncStream<MeterEvent> {
        AsyncStream { sink in
            sink.onTermination = { [weak self] _ in self?.disconnect() }
            DispatchQueue(label: "VoltScope.USB", qos: .userInitiated).async {
                do {
                    try self.run(sink)
                    sink.yield(.closed("连接已断开"))
                } catch {
                    sink.yield(.closed(error.localizedDescription))
                }
                sink.finish()
            }
        }
    }
    public func disconnect() { lock.withLock { stopped = true; pending = nil } }
    public func requestConfirmedScan() { lock.withLock { if !stopped && pending == nil { pending = (now,nil) } } }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func run(_ sink: AsyncStream<MeterEvent>.Continuation) throws {
        var context: OpaquePointer?
        guard libusb_init(&context) == 0 else { throw Failure("USB 初始化失败") }
        defer { libusb_exit(context) }
        guard let dev = libusb_open_device_with_vid_pid(context, 0x2e88, 0xc2c2) else {
            throw Failure("未找到 C2，请检查 PC USB 数据线和系统访问权限。")
        }
        defer { libusb_close(dev) }
        guard libusb_claim_interface(dev, 0) == 0 else {
            throw Failure("无法占用接口。请退出其他正在使用 C2 的软件。")
        }
        defer { libusb_release_interface(dev, 0) }

        func send(_ command: Command) throws {
            var bytes = command.bytes
            var size: Int32 = 0
            let rc = libusb_bulk_transfer(dev, 1, &bytes, 63, &size, 450)
            guard rc == 0, size == 63 else { throw Failure("USB 发送失败（\(rc)）") }
        }

        func transfer(_ slot: OfflineSlot?) throws -> OfflineTransfer {
            var result = OfflineTransfer()
            try send(slot.map(Command.download) ?? .directory)
            let deadline = now + 90
            var last = now
            var bytes = [UInt8](repeating: 0, count: 16384)
            while !lock.withLock({ stopped }), now < deadline, now-last < 6 {
                var count: Int32 = 0
                let rc = libusb_bulk_transfer(dev, 0x82, &bytes, 16384, &count, 250)
                guard rc == 0 || rc == LIBUSB_ERROR_TIMEOUT.rawValue else { throw Failure("离线读取中断") }
                if count > 0 {
                    last = now
                    if try result.accept(Array(bytes.prefix(Int(count))), slot: slot) { return result }
                }
            }
            throw OfflineError.timeout
        }

        var decoder = Decoder()
        func receive(_ timeout: UInt32) throws -> [MeterEvent] {
            var buffer = [UInt8](repeating: 0, count: 64)
            var n: Int32 = 0
            let rc = libusb_bulk_transfer(dev, 0x82, &buffer, 64, &n, timeout)
            guard rc == 0 || rc == LIBUSB_ERROR_TIMEOUT.rawValue else {
                throw Failure("USB 读取中断（\(rc)），请检查连接。")
            }
            return decoder.receive(Array(buffer.prefix(Int(n))), at: now)
        }

        Thread.sleep(forTimeInterval: 0.2)
        var verified = false
        var isPro = false
        for _ in 0..<5 {
            if lock.withLock({ stopped }) { return }
            try send(.identity)
            let until = now + 0.4
            repeat {
                for event in try receive(350) {
                    if case let .identity(name, _) = event {
                        guard name.hasPrefix("ATK-C2") else { throw Failure("型号不匹配：\(name)") }
                        sink.yield(event)
                        verified = true
                        isPro = name == "ATK-C2 Pro"
                    }
                }
            } while !verified && now < until
            if verified { break }
        }
        guard verified else { throw Failure("C2 型号查询超时，请重新连接。") }
        Thread.sleep(forTimeInterval: 0.05)
        func queryRate() throws -> SampleRate? {
            for _ in 0..<3 {
                try send(.queryRate)
                let deadline = now + 0.4
                repeat {
                    for event in try receive(200) {
                        if case let .rate(value) = event { return value }
                    }
                } while now < deadline
            }
            return nil
        }
        func settle() { Thread.sleep(forTimeInterval: 0.10) }
        guard let initial = try queryRate() else { throw Failure("无法确认采样率，请重新连接。") }
        decoder.rate = initial
        sink.yield(.rate(initial))
        settle()
        try send(.start)
        var capturing = false
        var captureDeadline: Double?
        defer {
            if capturing || captureDeadline != nil { try? send(.sniff(false)) }
            try? send(.stop)
        }
        var lastReading = now
        var scanLock = ScanGuard()
        var scanTime: Double?
        var manual: ManualPD?
        var latestVolts = 0.0
        func processManual(_ events: [MeterEvent]) throws {
            guard let action = manual?.process(events,now:now) else { return }
            switch action {
            case .select(let target):
                try lock.withLock {
                    guard !stopped, !capturing, captureDeadline == nil, pending == nil,
                          captureRequest == nil, archiveRequest == nil, requestedRate == nil else {
                        manual = nil
                        sink.yield(.manualFeedback("设备状态变化，已取消。"))
                        return
                    }
                    scanTime = now
                    try send(.selectPD(target))
                }
            case .finish(let message):
                manual = nil
                sink.yield(.manualFeedback(message))
            }
        }
        while !lock.withLock({ stopped }) {
            if let enabled = lock.withLock({ () -> Bool? in
                defer { captureRequest = nil }
                return captureRequest
            }) {
                guard !enabled || (now - (scanTime ?? -.infinity) >= 120 && lock.withLock({ pending == nil })) else {
                    sink.yield(.capture(false,0))
                    continue
                }
                try send(.sniff(enabled))
                captureDeadline = now + 3
                scanLock = ScanGuard()
            }
            if let deadline = captureDeadline, now > deadline { throw Failure("PD 分析模式未确认，请重新连接。") }
            let archive = lock.withLock { () -> ArchiveRequest? in
                defer { archiveRequest = nil }
                return archiveRequest
            }
            if let archive {
                guard now - (scanTime ?? -.infinity) >= 120, lock.withLock({ pending == nil }) else {
                    sink.yield(.offline(.failed("检测期间不能读取离线数据。")))
                    continue
                }
                try send(.stop)
                settle()
                do {
                    let entries = try transfer(nil).slots
                    if case let .load(slot) = archive {
                        guard entries.contains(slot) else { throw OfflineError.changed }
                        let data = try transfer(slot).payload
                        guard try transfer(nil).slots.contains(slot) else { throw OfflineError.changed }
                        sink.yield(.offline(.imported(slot, try slot.csv(data))))
                    } else { sink.yield(.offline(.list(entries))) }
                } catch { sink.yield(.offline(.failed(error.localizedDescription))) }
                if lock.withLock({ stopped }) { return }
                decoder = Decoder()
                guard let resumed = try queryRate() else { throw Failure("读取记录后无法确认采样率，请重新连接。") }
                decoder.rate = resumed
                sink.yield(.rate(resumed))
                scanLock = ScanGuard()
                try send(.start)
                lastReading = now
            }
            let change = lock.withLock {
                defer { requestedRate = nil }
                return requestedRate
            }
            if let change {
                if now - (scanTime ?? -.infinity) < 120 || lock.withLock({ pending != nil }) {
                    sink.yield(.rateFailed("协议检测期间不能切换采样率。"))
                } else {
                    let old = decoder.rate
                    scanLock = ScanGuard()
                    try send(.stop)
                    settle()
                    try send(.setRate(change))
                    settle()
                    // Drain the SET acknowledgement and any final old samples.
                    let drainUntil = now + 0.45
                    while now < drainUntil {
                        let batch = try receive(60)
                        if batch.isEmpty { break }
                    }
                    var confirmed = try queryRate()
                    if confirmed != change {
                        settle()
                        confirmed = try queryRate()
                    }
                    if confirmed != change {
                        try send(.setRate(old))
                        settle()
                        confirmed = try queryRate()
                        sink.yield(.rateFailed("设备未确认所选采样率，已尝试恢复原档位。"))
                    }
                    guard let actual = confirmed else { throw Failure("采样率回读失败，请重新连接确认。") }
                    decoder.rate = actual
                    sink.yield(.rate(actual))
                    settle()
                    try send(.start)
                    lastReading = now
                }
            }
            var fresh = false
            let events = try receive(1100)
            try processManual(events)
            for event in events {
                switch event {
                case let .sample(s):
                    fresh = true
                    lastReading = s.time
                    latestVolts = s.volts
                    scanLock.observe(s)
                case .capture(let enabled, _):
                    capturing = enabled
                    captureDeadline = nil
                    lastReading = now
                    scanLock = ScanGuard()
                case .result: scanTime = now
                case .rate: continue
                default: break
                }
                sink.yield(event)
            }
            // Never enqueue a scan across a reconnect, retry a write, or send
            // from a timer. Require a new unloaded sample AFTER confirmation.
            if let request = lock.withLock({ pending }), fresh || now-request.time > 2 {
                try lock.withLock {
                    pending = nil
                    guard !stopped, !capturing, captureDeadline == nil, fresh, lastReading >= request.time, now-request.time <= 2,
                          request.target == nil || (isPro && (4...5.5).contains(latestVolts)),
                          scanLock.ready(at: now), now - (scanTime ?? -.infinity) > 120 else {
                        sink.yield(.scanDenied)
                        return
                    }
                    scanTime = now
                    scanLock = ScanGuard()
                    sink.yield(.scanSent)
                    if let target = request.target {
                        manual = ManualPD(target, at:now)
                        try send(.pdQuery)
                    } else {
                        try send(.scan)
                    }
                }
            }
            if !capturing && captureDeadline == nil && now-lastReading > 5 && now-(scanTime ?? -.infinity) > 120 {
                throw Failure("未收到有效测量帧，请检查测试仪后重新连接。")
            }
        }
    }
}
