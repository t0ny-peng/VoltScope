import SwiftUI
import MeterCore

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
    var rateEnabled: Bool {
        live != nil && idle && !warning && rate != nil
    }
    func changeRate(_ choice: SampleRate) {
        guard rateEnabled, choice != rate, let link, link.sampleRates.contains(choice) else { return }
        requested = choice
        link.setRate(choice)
    }
    @Published private(set) var rules = RecordingRules()
    @Published private(set) var armed = false
    @Published private(set) var alarmText: String?
    @Published private(set) var events = [String]()
    @Published private(set) var slots = [OfflineSlot]()
    @Published private(set) var readingOffline = false
    @Published private(set) var offlineMessage = "点击「读取槽位」查看仪表内的记录。"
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
    var idle: Bool { !capturing && !readingOffline && !armed && !scanning && requested == nil && journal == nil }
    var canArm: Bool { idle && live != nil && !channels.isEmpty }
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
    private func log(_ text: String) {
        events.insert(Date.now.formatted(date: .omitted, time: .standard) + "  " + text, at: 0)
        if events.count > 100 { events.removeLast() }
    }
    private func evaluate(_ s: Reading) {
        if rules.alertEnabled {
            if alarmTimer.matches(rules.alarm, s) {
                if alarmText == nil {
                    let c = rules.alarm.channel
                    let text = "\(c.title)告警 · \(number(s[c])) \(c.unit)"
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
                let file = recordingFolder.appendingPathComponent("C2 槽位\(slot.id+1) \(UUID().uuidString.prefix(8)).csv")
                try data.write(to: file, options: .withoutOverwriting)
                refresh()
                selectedRecording = recordings.first { $0.url == file.resolvingSymlinksInPath() }
                offlineMessage = "已导入 \(slot.count) 点 · \(file.lastPathComponent)"
            } catch { offlineMessage = error.localizedDescription }
        case .failed(let reason): slots = []; offlineMessage = reason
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
    @Published private(set) var archiveError: String?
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
    private var lastScan: Double?
    private var recordStart = 0.0
    private var lastDraw = 0.0
    private(set) var samples: [Reading] = []
    private(set) var energy = 0.0, charge = 0.0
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
    var scanning: Bool { pending || clock-(lastScan ?? -.infinity) < 120 }
    var canScan: Bool {
        link?.supportsScan == true && idle && !warning &&
        live != nil && scanGuard.ready(at: now())
    }
    var scanMessage: String {
        if pending { return "等待新的空载读数…" }
        if let lastScan, scanning {
            return "检测请求已发出 · 还需等待 \(Int(max(0,120-clock+lastScan))) 秒才能再次检测"
        }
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
        archiveError = failure.map { "部分记录无法读取。\($0.localizedDescription)" }
        recordings = files.sorted {
            if $0.url.lastPathComponent == $1.url.lastPathComponent { return $0.relativePath < $1.relativePath }
            return $0.url.lastPathComponent > $1.url.lastPathComponent
        }
        let previous = selectedRecording?.url
        selectedRecording = recordings.first { $0.url == previous } ?? recordings.first
        // The contents may have changed even if the list of URLs is identical.
        recordingRevision += 1
    }

    func deleteRecording(_ file: RecordingFile, moveToTrash: (URL) throws -> Void = {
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
            self.error = "无法将「\(file.relativePath)」移到废纸篓。\n\(error.localizedDescription)"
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
        started = nil
        energy = 0
        charge = 0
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
                case .manualFeedback(let text):
                    lastScan = now()
                    manualMessage = text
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
                    lastScan = now()
                    results = []
                case .scanDenied:
                    manualMessage = nil
                    pending = false
                    error = "未通过发送前检查，已取消检测。"
                case let .result(n, supported, text):
                    markHazard()
                    lastScan = now()
                    results.append(Detection(index: n, supported: supported, text: text))
                case let .closed(message):
                    endRecording()
                    if manualMessage != nil { manualMessage = "已断开，输出状态未知。" }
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
        if let prior = samples.last {
            let dt = s.time-prior.time
            if dt > 0 && dt < 2 {
                energy += (s.watts+prior.watts)*dt/7200
                charge += (s.amps+prior.amps)*dt/7.2
            }
        }
        if started == nil { started = s.time }
        samples.append(s)
        if s.time - (samples.first?.time ?? 0) > 65 {
            samples.removeAll { $0.time < s.time-60 }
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
        guard let sample = live, !capturing, !readingOffline, journal == nil, !scanning, requested == nil else { return }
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
    @Published private(set) var manualMessage: String?
    var canTrigger: Bool {
        canScan && link is C2USB && name == "ATK-C2 Pro" && (4...5.5).contains(live?.volts ?? 0)
    }
    func confirmPD(_ target: FixedPD) {
        guard canTrigger, let usb = link as? C2USB else { error = "当前状态不允许手动调压。"; return }
        markHazard()
        pending = true
        manualMessage = "准备请求 PD \(target.rawValue) V。查询档位后将再次核对空载条件。"
        usb.requestConfirmedPD(target)
    }
    func confirmScan() {
        guard canScan else { error = "当前状态不允许检测。"; return }
        markHazard()
        pending = true
        manualMessage = nil
        link?.requestConfirmedScan()
    }
    var mayClear: Bool {
        !scanning && (link == nil || (live?.volts ?? 10) < 0.5)
    }
    func clearWarning() {
        guard mayClear else { return }
        warning = false
        defaults.set(false, forKey: "scanUnverified")
    }
}
