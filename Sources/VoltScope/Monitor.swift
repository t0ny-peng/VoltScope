import SwiftUI
import MeterCore

enum MeasurementReset {
    case all, waveform, totals
}

enum Page: String, CaseIterable {
    case live = "实时监测", history = "历史记录", scan = "协议检测", pd = "PD 分析", compare = "对比报告", accessories = "工具", ripple = "纹波"
    var symbol: String {
        switch self {
        case .live: "waveform.path.ecg"
        case .history: "clock.arrow.circlepath"
        case .scan: "bolt.shield"
        case .pd: "list.bullet.rectangle"
        case .ripple: "waveform.path"
        case .compare: "chart.line.uptrend.xyaxis"
        case .accessories: "wrench.and.screwdriver"
        }
    }
}

func number(_ n: Double, _ digits: Int = 4) -> String {
    String(format: "%.*f", digits, n)
}

func duration(_ seconds: Double) -> String {
    let n = Int(max(0, seconds))
    return String(format: "%02d:%02d:%02d", n/3600, n/60%60, n%60)
}

struct Detection: Identifiable {
    let id = UUID()
    let index: Int
    let supported: Bool
    let text: String
}

struct RecordingFile: Hashable {
    let url: URL
    let relativePath: String
    let fileID: UInt64?
}

@MainActor final class Monitor: ObservableObject {
    @Published var page = Page.live
    @Published var rate: SampleRate?
    @Published var requested: SampleRate?
    // A warning must block further power control, but it does not invalidate
    // passive readings. During manual PD only a verified, fresh output qualifies.
    private var measurementBlock: DisplayMessage? {
        if link == nil { return "未连接仪表" }
        if pending { return "正在启动自动检测" }
        if cooldown > 0 { return .cooldown(cooldown) }
        if capturing { return "请先停止 PD 监听" }
        if readingOffline { return "正在导入表内记录" }
        if requested != nil { return "正在切换采样率" }
        if endingPD { return "正在退出 PD 控制" }
        switch pdStatus {
        case .connecting: return "正在连接 PD"
        case .selecting: return "等待仪表确认电压"
        case .stabilizing: return "等待 PD 电压稳定"
        case .ready(_, let output):
            guard let s = live, (0...1.25).contains(now() - s.time),
                  output.matches(s.volts), abs(s.amps) < 0.005 else {
                return "等待有效的 PD 空载读数"
            }
        case .idle, .ended: break
        }
        return live == nil ? "等待实时读数" : nil
    }
    var rateDisabledReason: DisplayMessage? {
        if link?.sampleRates.isEmpty == true { return "此连接不支持切换采样率" }
        if journal != nil { return "请先停止记录" }
        if armed { return "请先取消自动等待" }
        if let reason = measurementBlock { return reason }
        return rate == nil ? "等待读取仪表采样率" : nil
    }
    var rateEnabled: Bool { rateDisabledReason == nil }
    var recordingDisabledReason: DisplayMessage? {
        if journal != nil { return "正在记录" }
        if channels.isEmpty { return "请先选择记录通道" }
        return measurementBlock
    }
    func changeRate(_ choice: SampleRate) {
        guard rateEnabled, choice != rate, let link, link.sampleRates.contains(choice) else { return }
        requested = choice
        link.setRate(choice)
    }
    @Published private(set) var rules = RecordingRules()
    @Published private(set) var armed = false
    @Published private(set) var alarmText: DisplayMessage?
    @Published private(set) var events = [DisplayMessage]()
    @Published private(set) var slots = [OfflineSlot]()
    @Published private(set) var readingOffline = false
    @Published private(set) var offlineMessage: DisplayMessage = "点击「读取槽位」查看仪表内的记录。"
    private var startTimer = RuleTimer(), stopTimer = RuleTimer(), alarmTimer = RuleTimer()
    @Published var capturePending = false
    @Published private(set) var captureHz = 0
    @Published private(set) var pdLog = PacketLog()
    var capturing: Bool { capturePending || captureHz > 0 }
    func toggleCapture() {
        guard let usb = link as? C2USB, !capturePending,
              captureHz > 0 || (idle && !warning && live != nil) else { return }
        if captureHz == 0 { pdLog = PacketLog() }
        capturePending = true
        usb.capture(captureHz == 0)
    }
    var idle: Bool { !pdStatus.active && !capturing && !readingOffline && !armed && !scanning && requested == nil && journal == nil }
    var canArm: Bool { !armed && recordingDisabledReason == nil }
    var canReadOffline: Bool { idle && !warning && link is C2USB && live != nil }

    func configure(_ settings: RecordingRules, arm: Bool) {
        guard !armed, !arm || canArm else { return }
        rules = settings
        defaults.set(try? JSONEncoder().encode(settings), forKey: "recordingRules")
        alarmTimer = RuleTimer()
        alarmText = nil
        startTimer = RuleTimer()
        stopTimer = RuleTimer()
        armed = arm
    }
    func disarm() { armed = false }
    private func log(_ text: DisplayMessage) {
        let date = Date.now
        events.insert(DisplayMessage { lang in
            let style = Date.FormatStyle(date: .omitted, time: .standard, locale: Locale(identifier:lang.rawValue))
            return date.formatted(style) + "  " + text.render(lang)
        }, at: 0)
        if events.count > 100 { events.removeLast() }
    }
    private func evaluate(_ s: Reading) {
        if rules.alertEnabled {
            if alarmTimer.matches(rules.alarm, s) {
                if alarmText == nil {
                    let c = rules.alarm.channel
                    let text = DisplayMessage { $0.text("%@告警 · %@ %@", $0[c.title], number(s[c]), c.unit) }
                    alarmText = text
                    log(text)
                }
            } else if alarmText != nil { alarmText = nil; log("告警解除") }
        }
        guard armed else { return }
        if journal == nil && startTimer.matches(rules.start,s) {
            beginRecording()
            if journal == nil { disarm() } else { log("自动开始记录") }
        } else if journal != nil && stopTimer.matches(rules.stop,s) {
            endRecording()
            log("自动停止记录")
        }
    }
    func readOffline(_ slot: OfflineSlot?) {
        guard canReadOffline, let usb = link as? C2USB else { return }
        readingOffline = true
        offlineMessage = "正在读取，请勿拔线…"
        scanGuard = ScanGuard()
        usb.readOffline(slot)
    }
    func acceptOffline(_ result: OfflineResult) {
        readingOffline = false
        switch result {
        case .list(let list):
            slots = list
            offlineMessage = list.isEmpty ? "没有离线记录。" : "请选择需要导入的记录。"
        case let .imported(slot, data):
            do {
                try FileManager.default.createDirectory(at: recordingFolder, withIntermediateDirectories: true)
                let file = recordingFolder.appendingPathComponent("C2 Slot-\(slot.id+1) \(UUID().uuidString.prefix(8)).csv")
                try data.write(to: file, options: .withoutOverwriting)
                refresh()
                selectedRecording = recordings.first { $0.url == file.resolvingSymlinksInPath() }
                offlineMessage = DisplayMessage { $0.text("已导入 %@ 点 · %@", slot.count, file.lastPathComponent) }
            } catch { offlineMessage = DisplayMessage(error.localizedDescription) }
        case .failed(let reason): slots = []; offlineMessage = DisplayMessage(reason)
        }
    }

    @Published var status = "尚未连接"
    @Published var name = "ATK C2"
    @Published var firmware = ""
    @Published var link: MeterTransport?
    @Published var passive = "等待识别"
    @Published var journal: Journal?
    @Published var channels = Set(Channel.primary)
    @Published private(set) var recordings: [RecordingFile] = []
    @Published var selectedRecording: RecordingFile?
    @Published private(set) var recordingRevision = 0
    @Published private(set) var archiveError: DisplayMessage?
    @Published var error: String?
    @Published var results: [Detection] = []
    @Published var pending = false
    @Published var warning = false
    @Published var clock: Double

    private let makeLink: () -> MeterTransport
    private let recordingFolder: URL
    private var activeRecordingID: UInt64?
    private let defaults: UserDefaults
    private let now: () -> Double
    private var scanGuard = ScanGuard()
    private var lastAutoScan: Double?
    private var recordStart = 0.0
    private var lastDraw = 0.0
    private(set) var samples: [Reading] = []
    private(set) var energy = 0.0, charge = 0.0
    private var startNewIntegral = false
    @Published private(set) var waveformRevision = 0
    private var waveformStart = 0

    // A display reset must not interrupt live readouts, rate estimation,
    // safety checks, or the stream being written to an active journal.
    var waveformSamples: ArraySlice<Reading> { samples[waveformStart...] }

    func resetMeasurements(_ scope: MeasurementReset) {
        if scope != .waveform {
            energy = 0
            charge = 0
            startNewIntegral = true
        }
        if scope == .all { started = nil }
        if scope != .totals {
            waveformStart = samples.count
            waveformRevision += 1
        } else {
            objectWillChange.send()
        }
    }
    private(set) var recorded = 0
    private(set) var started: Double?
    var elapsed: Double { max(0, (samples.last?.time ?? clock) - (started ?? clock)) }
    var recordingTime: Double { max(0, clock - recordStart) }
    var live: Reading? {
        guard link != nil, let s = samples.last, clock - s.time < 2 else { return nil }
        return s
    }
    var frequency: Double? {
        let tail = samples.suffix(max(8, (rate?.rawValue ?? 2)*2))
        guard live != nil, let a = tail.first, let b = tail.last, b.time > a.time else { return nil }
        return Double(tail.count-1)/(b.time-a.time)
    }
    private func resetAutoCooldown() {
        lastAutoScan = now()
        defaults.set(Date().addingTimeInterval(120), forKey: "autoScanDeadline")
    }
    var cooldown: Int {
        guard let lastAutoScan else { return 0 }
        return Int(ceil(max(0,120 - (max(clock,now()) - lastAutoScan))))
    }
    var scanning: Bool { pending || cooldown > 0 }
    var canScan: Bool {
        link?.supportsScan == true && idle && !warning &&
        live != nil && scanGuard.ready(at: now())
    }
    var scanMessage: DisplayMessage {
        if pending { return "等待新的空载读数…" }
        if pdStatus.active { return "PD 控制期间严禁接入负载。" }
        if cooldown > 0 { return .cooldown(cooldown) }
        if warning { return "请先完成断电检查。" }
        if link?.supportsScan == false { return "蓝牙仅支持读取，请改用 USB。" }
        if capturing { return "请先停止 PD 监听。" }
        if readingOffline { return "请等待读取表内记录完成。" }
        if journal != nil { return "请先停止记录。" }
        if armed { return "请先取消自动等待。" }
        guard let s = live else { return "等待有效的实时读数。" }
        if abs(s.amps) >= 0.005 { return "电流达到 5 mA，已锁定。请拔掉所有受电设备。" }
        if s.volts > 5.5 { return "电压超过 5.5 V，已锁定。请断开充电器并检查接线。" }
        return canScan ? "电流低于阈值，仍须人工确认输出端已拔空。" : "等待连续 3 秒低电流读数…"
    }

    init(recordingFolder: URL = Journal.folder,
         defaults: UserDefaults = .standard,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         makeLink: @escaping () -> MeterTransport = { C2USB() }) {
        self.recordingFolder = recordingFolder
        self.defaults = defaults
        self.now = now
        self.clock = now()
        self.makeLink = makeLink
        if let data = defaults.data(forKey: "recordingRules"), let settings = try? JSONDecoder().decode(RecordingRules.self, from: data) { rules = settings }
        warning = defaults.bool(forKey: "scanUnverified")
        if warning, let deadline = defaults.object(forKey: "autoScanDeadline") as? Date {
            let remaining = min(120,deadline.timeIntervalSinceNow)
            if remaining > 0 { lastAutoScan = clock - (120 - remaining) }
        }
        refresh()
    }

    func refresh() {
        let root = recordingFolder.resolvingSymlinksInPath()
        let active = journal?.url.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileIdentifierKey]
        var files: [RecordingFile] = []
        var failure: Error?
        if FileManager.default.fileExists(atPath: root.path),
           let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
               options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                   failure = error
                   return true
               }) {
            for case let entry as URL in entries where entry.pathExtension.lowercased() == "csv" {
                do {
                    let values = try entry.resourceValues(forKeys: keys)
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    if let activeRecordingID, values.fileIdentifier == activeRecordingID { continue }
                    // Enumeration can return /private/var for a folder opened via /var.
                    let url = entry.resolvingSymlinksInPath()
                    guard url != active, url.pathComponents.starts(with: root.pathComponents) else { continue }
                    let path = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    files.append(RecordingFile(url: url, relativePath: path, fileID: values.fileIdentifier))
                } catch { failure = error }
            }
        }
        archiveError = failure.map { error in DisplayMessage { $0.text("部分记录无法读取。%@", error.localizedDescription) } }
        recordings = files.sorted {
            if $0.url.lastPathComponent == $1.url.lastPathComponent { return $0.relativePath < $1.relativePath }
            return $0.url.lastPathComponent > $1.url.lastPathComponent
        }
        let previous = selectedRecording?.url
        selectedRecording = recordings.first { $0.url == previous } ?? recordings.first
        // The contents may have changed even if the list of URLs is identical.
        recordingRevision += 1
    }

    func deleteRecording(_ file: RecordingFile, language: AppLanguage = .chinese, moveToTrash: (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }) {
        defer { refresh() }
        do {
            // Read fresh metadata in case Finder replaced a file or a parent directory.
            let url = URL(fileURLWithPath: file.url.path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileIdentifierKey])
            guard recordings.contains(file), url.resolvingSymlinksInPath() == file.url,
                  url != journal?.url.resolvingSymlinksInPath(), values.isRegularFile == true,
                  let id = file.fileID, values.fileIdentifier == id, id != activeRecordingID else {
                error = "记录已变更，已取消删除。请重新选择文件。"
                return
            }
            try moveToTrash(url)
        } catch {
            self.error = language.text("无法将「%@」移到废纸篓。\n%@", file.relativePath, error.localizedDescription)
        }
    }

    func connect(using selected: MeterTransport? = nil) {
        guard link == nil else { return }
        let device = selected ?? makeLink()
        name = "ATK C2"
        firmware = ""
        rate = nil
        requested = nil
        link = device
        status = "正在连接…"
        samples = []
        resetMeasurements(.all)
        passive = "等待识别"
        scanGuard = ScanGuard()
        Task {
            for await event in device.open() {
                switch event {
                case let .rate(value):
                    status = "等待数据…"
                    rate = value
                    requested = nil
                    samples.removeAll(keepingCapacity: true)
                    waveformStart = 0
                    scanGuard = ScanGuard()
                case let .rateFailed(message):
                    requested = nil
                    error = message
                case let .identity(model, fw):
                    name = model; firmware = fw; status = "等待数据…"
                case let .passive(text):
                    if text != passive { passive = text }
                case let .sample(s): ingest(s)
                case .pdResponse: break
                case .pdStatus(let state):
                    guard pdStatus.active else { break }
                    if !endingPD || !state.active { pdStatus = state }
                    if !state.active { endingPD = false }
                case .capture(let enabled, let hz):
                    if !enabled && capturePending && captureHz == 0 { error = "设备未能启用 PD 抓包。" }
                    capturePending = false
                    captureHz = enabled ? hz : 0
                    if enabled { pdLog.hz = hz }
                    scanGuard = ScanGuard()
                case .packet(let p): if captureHz > 0 { pdLog.append(p) }
                case .offline(let result): acceptOffline(result)
                case .scanSent:
                    pending = false
                    resetAutoCooldown()
                    results = []
                case .scanDenied:
                    pending = false
                    error = "未通过发送前检查，已取消检测。"
                case let .result(n, supported, text):
                    markHazard()
                    resetAutoCooldown()
                    results.append(Detection(index: n, supported: supported, text: text))
                case let .closed(message):
                    endRecording()
                    if pdStatus.active { pdStatus = .ended("USB 已断开，输出状态未知。") }
                    endingPD = false
                    capturePending = false
                    captureHz = 0
                    readingOffline = false
                    slots = []
                    offlineMessage = "请连接 USB 并重新读取。"
                    alarmTimer = RuleTimer()
                    alarmText = nil
                    link = nil
                    requested = nil
                    pending = false
                    status = message
                    scanGuard = ScanGuard()
                }
            }
        }
    }

    private func ingest(_ s: Reading) {
        if status != "已连接" { status = "已连接" }
        scanGuard.observe(s)
        if !startNewIntegral, let prior = samples.last {
            let dt = s.time-prior.time
            if dt > 0 && dt < 2 {
                energy += (s.watts+prior.watts)*dt/7200
                charge += (s.amps+prior.amps)*dt/7.2
            }
        }
        startNewIntegral = false
        if started == nil { started = s.time }
        samples.append(s)
        if s.time - (samples.first?.time ?? 0) > 65 {
            let count = samples.count
            samples.removeAll { $0.time < s.time-60 }
            waveformStart = max(0, waveformStart - (count - samples.count))
        }
        if let journal {
            do { try journal.append(s); recorded += 1 }
            catch { self.error = error.localizedDescription; endRecording() }
        }
        evaluate(s)
        if s.time-lastDraw > 0.09 {
            lastDraw = s.time
            clock = s.time
        }
    }

    func beginRecording() {
        guard recordingDisabledReason == nil, let sample = live else { return }
        do {
            let new = try Journal(directory: recordingFolder, channels: channels)
            try new.append(sample)
            recorded = 1
            recordStart = sample.time
            // Finder can move or rename the file while its handle is still open.
            activeRecordingID = try? new.url.resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier
            journal = new
        } catch { self.error = error.localizedDescription }
    }
    func endRecording() {
        disarm()
        guard let journal else { return }
        do { try journal.finish() }
        catch { self.error = error.localizedDescription }
        self.journal = nil
        activeRecordingID = nil
        refresh()
    }
    func disconnect() {
        endRecording()
        link?.disconnect()
    }
    private func markHazard() {
        if !warning {
            warning = true
            defaults.set(true, forKey: "scanUnverified")
        }
    }
    @Published private(set) var pdStatus = PDStatus.idle
    @Published private(set) var endingPD = false

    var canConnectPD: Bool {
        guard canScan, link is PDTransport, name == "ATK-C2 Pro", let v = live?.volts else { return false }
        return v < 0.5 || FixedPD.v5.matches(v)
    }
    func connectPD() {
        guard canConnectPD, let usb = link as? PDTransport else { return }
        markHazard()
        pdStatus = .connecting
        results = []
        usb.connectPD()
    }
    func canSelectPD(_ target: FixedPD) -> Bool {
        guard case .ready(let list, let current) = pdStatus else { return false }
        return warning && link is PDTransport && name == "ATK-C2 Pro"
            && list.contains(target) && current != target && measurementBlock == nil
            && !armed && journal == nil
    }
    func confirmPD(_ target: FixedPD) {
        guard canSelectPD(target), let usb = link as? PDTransport else { return }
        pdStatus = .selecting(target)
        usb.requestConfirmedPD(target)
    }
    func endPD() {
        guard pdStatus.active, !endingPD, let usb = link as? PDTransport else { return }
        endingPD = true
        usb.endPD()
    }
    func confirmScan() {
        guard canScan else { error = "当前状态不允许检测。"; return }
        markHazard()
        pending = true
        pdStatus = .idle
        link?.requestConfirmedScan()
    }
    var mayClear: Bool {
        !scanning && !pdStatus.active && requested == nil && (link == nil || (live?.volts ?? 10) < 0.5)
    }
    func clearWarning() {
        guard mayClear else { return }
        warning = false
        pdStatus = .idle
        defaults.set(false, forKey: "scanUnverified")
        defaults.removeObject(forKey: "autoScanDeadline")
    }
}
