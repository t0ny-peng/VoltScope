import SwiftUI
import XCTest
@testable import MeterCore
@testable import VoltScope

private final class SimulatedMeter: PDTransport {
    var pdStarts = 0, pdEnds = 0
    var selected: [FixedPD] = []
    func connectPD() { pdStarts += 1 }
    func requestConfirmedPD(_ target: FixedPD) { selected.append(target) }
    func endPD() { pdEnds += 1; emit(.pdStatus(.ended("控制已停止"))) }
    let label = "Test"
    var supportsScan = true
    let sampleRates: [SampleRate] = [.s2, .s500]
    private let events = AsyncStream<MeterEvent>.makeStream()
    private(set) var opens = 0
    private(set) var scans = 0
    private(set) var rates: [SampleRate] = []

    func open() -> AsyncStream<MeterEvent> {
        opens += 1
        return events.stream
    }

    func emit(_ event: MeterEvent) { events.continuation.yield(event) }
    func disconnect() {
        emit(.closed("Disconnected"))
        events.continuation.finish()
    }
    func requestConfirmedScan() { scans += 1 }
    func setRate(_ rate: SampleRate) { rates.append(rate) }
}

@MainActor
private final class Session {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let suite = "VoltScopeTests." + UUID().uuidString
    lazy var defaults = UserDefaults(suiteName: suite)!
    var meter = SimulatedMeter()
    var time = 103.0
    lazy var monitor = makeMonitor()

    func makeMonitor() -> Monitor {
        Monitor(recordingFolder: folder, defaults: defaults,
                now: { [unowned self] in self.time },
                makeLink: { [unowned self] in self.meter })
    }

    func start() async throws {
        monitor.connect()
        meter.emit(.identity("ATK-C2 Pro", "2.4.4"))
        meter.emit(.rate(.s2))
        try await waitFor { self.monitor.rate == .s2 }
    }

    func sample(_ time: Double, amps: Double = 0, volts: Double = 5) {
        meter.emit(.sample(Reading(time: time, volts: volts, amps: amps,
                                    dp: 1, dm: 2, cc1: 3, cc2: 4)))
    }

    func unloaded() async throws {
        for t in 100...103 { sample(Double(t)) }
        try await waitFor { self.monitor.live?.time == 103 }
    }

    func finish() {
        meter.disconnect()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

// Wait for observable state, never for the hardware sampling interval.
@MainActor
private func waitFor(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !predicate() {
        if ContinuousClock.now >= deadline {
            XCTFail("Timed out waiting for meter event", file: file, line: line)
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
final class MonitorTests: XCTestCase {
    func testConnectAndPassiveUpdatesNeverRequestControlCommands() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        s.monitor.connect()
        s.monitor.page = .scan
        try await s.unloaded()
        s.meter.emit(.passive("PD3.0"))
        try await waitFor { s.monitor.passive == "PD3.0" }
        XCTAssertEqual(s.monitor.name, "ATK-C2 Pro")
        XCTAssertEqual(s.monitor.firmware, "2.4.4")
        XCTAssertEqual(s.meter.opens, 1)
        XCTAssertEqual(s.meter.scans, 0)
        XCTAssertTrue(s.meter.rates.isEmpty)
        XCTAssertTrue(s.monitor.canScan)
    }
}

extension MonitorTests {
    func testSignedTrapezoidalIntegrationSkipsGaps() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        s.sample(100, amps: 1)
        s.sample(101, amps: 3, volts: 9)
        s.sample(103, amps: -1) // Two-second gap must not contribute.
        s.sample(104, amps: -2)
        try await waitFor { s.monitor.samples.count == 4 }
        // 16 J forward and 7.5 J reverse. Charge is in mAh, energy in Wh.
        XCTAssertEqual(s.monitor.energy, 8.5 / 3600, accuracy: 1e-10)
        XCTAssertEqual(s.monitor.charge, 0.5 / 3.6, accuracy: 1e-10)
        XCTAssertEqual(s.monitor.elapsed, 4)
        XCTAssertEqual(s.monitor.live?.watts, -10)
    }

    func testRateChangeRequiresAcknowledgementAndPreservesTotals() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        for i in 0...6 { s.sample(100 + Double(i)/2, amps: 1) }
        try await waitFor { s.monitor.samples.count == 7 }
        XCTAssertEqual(s.monitor.frequency, 2)
        s.monitor.changeRate(.s2)
        s.monitor.changeRate(.s1000) // Unsupported by this transport.
        s.monitor.changeRate(.s500)
        s.monitor.changeRate(.s500)
        XCTAssertEqual(s.meter.rates, [.s500])
        XCTAssertEqual(s.monitor.rate, .s2)
        XCTAssertEqual(s.monitor.requested, .s500)
        s.monitor.beginRecording()
        XCTAssertNil(s.monitor.journal)

        s.meter.emit(.rate(.s500))
        try await waitFor { s.monitor.rate == .s500 }
        XCTAssertNil(s.monitor.requested)
        XCTAssertTrue(s.monitor.samples.isEmpty)
        XCTAssertNil(s.monitor.frequency)
        s.sample(103.5, amps: 2)
        try await waitFor { s.monitor.live != nil }
        XCTAssertEqual(s.monitor.energy, 15.0 / 3600, accuracy: 1e-10)
        XCTAssertEqual(s.monitor.charge, 3.0 / 3.6, accuracy: 1e-10)
    }

    func testRateFailureUnlocksControlsAndKeepsConfirmedRate() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        s.monitor.changeRate(.s500)
        XCTAssertFalse(s.monitor.canScan)
        s.meter.emit(.rateFailed("No acknowledgement"))
        try await waitFor { s.monitor.requested == nil }
        XCTAssertEqual(s.monitor.error, "No acknowledgement")
        XCTAssertEqual(s.monitor.rate, .s2)
        XCTAssertTrue(s.monitor.rateEnabled)
    }

    func testUnexpectedDisconnectFinalizesSelectedChannelsAndReconnectResetsSession() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        s.monitor.channels = [.current, .cc2]
        s.monitor.beginRecording()
        let file = try XCTUnwrap(s.monitor.journal?.url)
        s.monitor.refresh()
        XCTAssertTrue(s.monitor.recordings.isEmpty)
        XCTAssertFalse(s.monitor.canScan)
        s.monitor.changeRate(.s500)
        XCTAssertTrue(s.meter.rates.isEmpty)
        s.sample(103.5, amps: -0.125)
        s.meter.disconnect()
        try await waitFor { s.monitor.link == nil }
        XCTAssertNil(s.monitor.live)
        XCTAssertNil(s.monitor.journal)
        XCTAssertEqual(s.monitor.recordings.map(\.url.lastPathComponent), [file.lastPathComponent])
        let saved = try Series.read(file, channel: .current)
        XCTAssertEqual(saved.channels, [.current, .cc2])
        XCTAssertEqual(saved.points.map(\.x), [0, 0.5])
        XCTAssertEqual(saved.points.map(\.y), [0, -0.125])
        XCTAssertEqual(try Series.read(file, channel: .cc2).mean, 4)
        XCTAssertLessThan(s.monitor.energy, 0)

        s.meter = SimulatedMeter()
        try await s.start()
        XCTAssertEqual(s.monitor.energy, 0)
        XCTAssertEqual(s.monitor.charge, 0)
        XCTAssertNil(s.monitor.started)
        XCTAssertTrue(s.monitor.samples.isEmpty)
        XCTAssertEqual(s.monitor.recordings.map(\.url.lastPathComponent), [file.lastPathComponent])
        XCTAssertNil(s.monitor.journal)
    }

    func testLiveBufferTrimmingDoesNotTruncateRecording() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        s.sample(100, amps: 1)
        try await waitFor { s.monitor.live != nil }
        s.monitor.beginRecording()
        let file = try XCTUnwrap(s.monitor.journal?.url)
        for i in 1...140 { s.sample(100 + Double(i)/2, amps: 1) }
        try await waitFor { s.monitor.recorded == 141 }
        s.monitor.endRecording()
        XCTAssertGreaterThan(try XCTUnwrap(s.monitor.samples.first).time, 100)
        XCTAssertEqual(s.monitor.elapsed, 70)
        XCTAssertEqual(s.monitor.charge, 70 / 3.6, accuracy: 1e-9)
        let saved = try Series.read(file)
        XCTAssertEqual(saved.count, 141)
        XCTAssertEqual(saved.duration, 70)
    }

    func testScanDeniedForUnsupportedStaleOrLoadedMeter() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        s.meter.supportsScan = false
        s.monitor.confirmScan()
        s.meter.supportsScan = true
        s.time = 105
        s.monitor.clock = s.time
        XCTAssertNil(s.monitor.live)
        s.monitor.confirmScan()
        s.sample(105, amps: -0.01)
        try await waitFor { s.monitor.live?.time == 105 }
        s.monitor.confirmScan()
        XCTAssertEqual(s.meter.scans, 0)
        XCTAssertFalse(s.monitor.pending)
        XCTAssertFalse(s.monitor.warning)
    }

    func testScanIsSingleShotAndWarningSurvivesRestart() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        s.monitor.confirmScan()
        s.monitor.confirmScan()
        XCTAssertTrue(s.monitor.pending)
        XCTAssertEqual(s.meter.scans, 1)
        XCTAssertTrue(s.makeMonitor().warning)
        s.meter.emit(.scanSent)
        try await waitFor { !s.monitor.pending }
        XCTAssertTrue(s.monitor.scanning)
        s.time = 115
        s.meter.emit(.result(2, true, "QC2.0"))
        try await waitFor { s.monitor.results.count == 1 }
        XCTAssertEqual(s.monitor.results.first?.text, "QC2.0")
        s.monitor.clock = 234 // The result restarts the 120-second cooldown.
        XCTAssertTrue(s.monitor.scanning)
        s.monitor.clock = 235
        XCTAssertFalse(s.monitor.scanning)
        s.monitor.clearWarning()
        XCTAssertTrue(s.monitor.warning, "Missing readings must not count as zero volts")
        s.sample(235, volts: 5)
        try await waitFor { s.monitor.live?.time == 235 }
        s.monitor.clearWarning()
        XCTAssertTrue(s.monitor.warning)
        s.sample(236, volts: 0)
        try await waitFor { s.monitor.live?.time == 236 }
        s.monitor.clearWarning()
        XCTAssertFalse(s.makeMonitor().warning)
        XCTAssertEqual(s.meter.scans, 1)
    }
}

extension MonitorTests {
    func testEmptyHistoryFillsWindow() async {
        let s = Session()
        defer { s.finish() }
        let monitor = s.monitor
        monitor.page = .history
        XCTAssertTrue(monitor.recordings.isEmpty)
        for warning in [false, true] {
            monitor.warning = warning
            for language in AppLanguage.allCases {
                let renderer = ImageRenderer(content: Dashboard(m: monitor, lang: .constant(language)))
                for size in [CGSize(width: 1240, height: 820), CGSize(width: 1863, height: 1208)] {
                    renderer.proposedSize = ProposedViewSize(size)
                    var measured = CGSize.zero
                    renderer.render { renderedSize, _ in measured = renderedSize }
                    XCTAssertEqual(measured, size, "Empty history, warning visible: \(warning)")
                }
            }
        }
    }

    func testArchiveSkipsActiveRecordingMovedInFinder() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        m.beginRecording()
        let original = try XCTUnwrap(m.journal?.url)
        let subfolder = s.folder.appending(path: "batch")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: subfolder.appending(path: "renamed.csv"))
        m.refresh()
        XCTAssertTrue(m.recordings.isEmpty)
        XCTAssertNil(m.selectedRecording)
        m.endRecording()
        XCTAssertEqual(m.selectedRecording?.relativePath, "batch/renamed.csv")
    }

    func testArchiveRefreshDiscoversNestedCSVAndPreservesSelection() async throws {
        let s = Session()
        defer { s.finish() }
        let m = s.monitor
        let fm = FileManager.default
        XCTAssertNil(m.selectedRecording)
        let nested = s.folder.appending(path: "手动导入/一月")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appending(path: "test.CSV")
        try Data("elapsed_s,IBUS_A\n0,1\n".utf8).write(to: file)
        try Data().write(to: s.folder.appending(path: "ignore.txt"))
        try fm.createDirectory(at: s.folder.appending(path: "folder.csv"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: s.folder.appending(path: "alias.csv"), withDestinationURL: file)
        m.refresh()
        XCTAssertEqual(m.recordings.map(\.relativePath), ["手动导入/一月/test.CSV"])
        let oldRevision = m.recordingRevision
        try Data("elapsed_s,VBUS_V\n0,5\n".utf8).write(to: file)
        m.refresh()
        XCTAssertGreaterThan(m.recordingRevision, oldRevision)
        let selected = try XCTUnwrap(m.selectedRecording)
        let chart = try Series.read(selected.url, channel: .current, fallbackToFirstChannel: true)
        XCTAssertEqual(chart.channel, .voltage)
        XCTAssertEqual(chart.mean, 5)
        XCTAssertThrowsError(try Series.read(selected.url, channel: .current))

        let other = s.folder.appending(path: "test.CSV")
        try fm.copyItem(at: file, to: other)
        try Data().write(to: s.folder.appending(path: "z.csv"))
        m.refresh()
        XCTAssertEqual(m.recordings.map(\.relativePath), ["z.csv", "test.CSV", "手动导入/一月/test.CSV"])
        XCTAssertEqual(m.selectedRecording, selected)
        try fm.removeItem(at: file)
        m.refresh()
        XCTAssertEqual(m.selectedRecording?.relativePath, "z.csv")
        try fm.removeItem(at: s.folder)
        m.refresh()
        XCTAssertNil(m.selectedRecording)
        XCTAssertTrue(m.recordings.isEmpty)
        XCTAssertNil(m.archiveError)
    }

    func testArchiveDeleteMovesOnlySelectedFileAndRefreshes() async throws {
        let s = Session()
        defer { s.finish() }
        let fm = FileManager.default
        let subfolder = s.folder.appending(path: "batch")
        try fm.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let first = s.folder.appending(path: "test.csv")
        let second = subfolder.appending(path: "test.csv")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let m = s.monitor
        m.selectedRecording = m.recordings.first { $0.relativePath == "batch/test.csv" }
        let selected = try XCTUnwrap(m.selectedRecording)
        let trash = s.folder.appending(path: "trashed")
        m.deleteRecording(selected) { try fm.moveItem(at: $0, to: trash) }
        XCTAssertNil(m.error)
        XCTAssertEqual(try Data(contentsOf: trash), Data([2]))
        XCTAssertEqual(try Data(contentsOf: first), Data([1]))
        XCTAssertEqual(m.recordings.count, 1)
        XCTAssertEqual(m.selectedRecording?.relativePath, "test.csv")
        m.deleteRecording(try XCTUnwrap(m.selectedRecording)) {
            try fm.moveItem(at: $0, to: s.folder.appending(path: "trashed2"))
        }
        XCTAssertNil(m.error)
        XCTAssertNil(m.selectedRecording)
        XCTAssertTrue(m.recordings.isEmpty)
    }

    func testArchiveDeleteRejectsReplacementsAndKeepsFileOnTrashFailure() async throws {
        let s = Session()
        defer { s.finish() }
        let fm = FileManager.default
        try fm.createDirectory(at: s.folder, withIntermediateDirectories: true)
        let url = s.folder.appending(path: "log.csv")
        try Data([1]).write(to: url)
        let m = s.monitor
        let original = try XCTUnwrap(m.selectedRecording)
        try fm.moveItem(at: url, to: s.folder.appending(path: "old"))
        try Data([2]).write(to: url)
        m.deleteRecording(original) { _ in XCTFail("Replacement must not be trashed") }
        XCTAssertNotNil(m.error)
        let replacement = try XCTUnwrap(m.selectedRecording)
        XCTAssertNotEqual(original, replacement)
        m.error = nil
        m.deleteRecording(replacement) { _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertNotNil(m.error)
        XCTAssertEqual(try Data(contentsOf: url), Data([2]))
        XCTAssertEqual(m.selectedRecording, replacement)
        try fm.removeItem(at: url)
        m.deleteRecording(replacement) { _ in XCTFail("Missing file must not be trashed") }
        XCTAssertNil(m.selectedRecording)
    }
}

extension MonitorTests {
    func testAutomaticRecordingAndAlarm() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        var rules = RecordingRules()
        rules.alertEnabled = true
        rules.alarm = Rule(delay: 0)
        rules.start.delay = 1; rules.stop.delay = 1
        m.configure(rules, arm: true)
        XCTAssertFalse(m.canScan)
        s.sample(104, amps: 1)
        s.sample(105, amps: 1)
        try await waitFor { m.journal != nil && m.alarmText != nil }
        s.sample(106); s.sample(107)
        try await waitFor { !m.armed && m.journal == nil }
        XCTAssertNil(m.alarmText)
        let file = try XCTUnwrap(m.selectedRecording)
        XCTAssertEqual(try Series.read(file.url).count, 3)
        XCTAssertEqual(m.events.count, 4)
    }
}

extension MonitorTests {
    func testEveryPageFillsWindowWithoutHardware() async {
        let s = Session()
        defer { s.finish() }
        checkDashboardSize(s)
    }

    func testEveryPageFillsWindowDuringMeasurementWithAlarm() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        var rules = RecordingRules()
        rules.alertEnabled = true
        rules.alarm = Rule(delay: 0)
        s.monitor.configure(rules, arm: false)
        for t in 104...130 { s.sample(Double(t), amps: 1.2) }
        try await waitFor { s.monitor.live?.time == 130 && s.monitor.alarmText != nil }
        s.monitor.results = [Detection(index: 0, supported: true, text: "PD")]
        checkDashboardSize(s)
    }

    private func checkDashboardSize(_ s: Session) {
        for page in Page.allCases {
            s.monitor.page = page
            for warning in [true, false] {
                s.monitor.warning = warning
                for size in [CGSize(width: 1040, height: 706), CGSize(width: 1863, height: 1208)] {
                    for language in AppLanguage.allCases {
                        let renderer = ImageRenderer(content: Dashboard(m: s.monitor, lang: .constant(language)))
                        renderer.proposedSize = ProposedViewSize(size)
                        var actual = CGSize.zero
                        renderer.render { measured, _ in actual = measured }
                        XCTAssertEqual(actual.width, size.width, accuracy: 0.01, "\(language) \(page) \(warning)")
                        XCTAssertEqual(actual.height, size.height, accuracy: 0.01, "\(language) \(page) \(warning)")
                    }
                }
            }
        }
    }
}

extension MonitorTests {
    func testPDConnectionSelectionAndExitAreSeparate() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        let m = s.monitor
        m.page = .scan
        for t in 100...103 { s.sample(Double(t),volts:0.002) }
        try await waitFor { m.canConnectPD }
        XCTAssertEqual(s.meter.pdStarts,0)
        m.connectPD()
        m.connectPD()
        m.confirmScan()
        m.confirmPD(.v9)
        XCTAssertEqual(s.meter.pdStarts,1)
        XCTAssertEqual(s.meter.scans,0)
        XCTAssertTrue(s.meter.selected.isEmpty)
        XCTAssertTrue(s.makeMonitor().warning)
        s.time = 107
        s.sample(107,volts:5.094)
        s.meter.emit(.pdStatus(.ready([.v5,.v9],.v5)))
        try await waitFor { m.canSelectPD(.v9) }
        for size in [CGSize(width:1040,height:706), CGSize(width:1863,height:1208)] {
            for language in AppLanguage.allCases {
                let renderer = ImageRenderer(content:Dashboard(m:m, lang: .constant(language)))
                renderer.proposedSize = ProposedViewSize(size)
                var actual = CGSize.zero
                renderer.render { measured, _ in actual = measured }
                XCTAssertEqual(actual.width, size.width, accuracy:0.01)
                XCTAssertEqual(actual.height, size.height, accuracy:0.01)
            }
        }
        m.confirmPD(.v15)
        XCTAssertTrue(s.meter.selected.isEmpty)
        m.confirmPD(.v9)
        m.confirmPD(.v9)
        XCTAssertEqual(s.meter.selected,[.v9])
        m.endPD()
        m.endPD()
        try await waitFor { !m.pdStatus.active }
        XCTAssertEqual(s.meter.pdEnds,1)
        XCTAssertTrue(m.warning)
        XCTAssertFalse(m.mayClear)
        XCTAssertFalse(m.canSelectPD(.v9))
        s.meter.emit(.pdStatus(.ready([.v5,.v9],.v9)))
        s.sample(108,volts:9)
        try await waitFor { m.live?.time == 108 }
        XCTAssertFalse(m.pdStatus.active)
    }

    func testPDDisconnectAndSafetyLock() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        s.meter.supportsScan = false
        m.connectPD()
        XCTAssertEqual(s.meter.pdStarts,0)
        s.meter.supportsScan = true
        m.connectPD()
        s.meter.disconnect()
        try await waitFor { m.link == nil }
        XCTAssertFalse(m.pdStatus.active)
        XCTAssertTrue(m.warning)
        XCTAssertTrue(s.makeMonitor().warning)
        XCTAssertFalse(m.canConnectPD)
    }
}

extension MonitorTests {
    func testStableManualPDAllowsRateAndCSVButDoesNotClearWarning() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        m.connectPD()
        XCTAssertFalse(m.scanning)
        XCTAssertFalse(m.rateEnabled)
        XCTAssertFalse(m.canArm)
        XCTAssertEqual(m.cooldown,0)
        s.meter.emit(.pdStatus(.stabilizing([.v5,.v9],.v5)))
        try await waitFor { m.pdStatus == .stabilizing([.v5,.v9],.v5) }
        m.changeRate(.s500)
        m.beginRecording()
        XCTAssertTrue(s.meter.rates.isEmpty)
        XCTAssertNil(m.journal)
        s.meter.emit(.pdStatus(.ready([.v5,.v9],.v5)))
        try await waitFor { m.rateEnabled }
        XCTAssertTrue(m.warning)
        XCTAssertTrue(m.canArm)
        XCTAssertFalse(m.mayClear)
        XCTAssertFalse(m.canScan)
        XCTAssertFalse(m.canReadOffline)
        m.confirmPD(.v9)
        XCTAssertFalse(m.rateEnabled)
        XCTAssertEqual(m.cooldown,0)
        s.time = 107
        s.sample(107,volts:9)
        s.meter.emit(.pdStatus(.ready([.v5,.v9],.v9)))
        try await waitFor { m.canArm }
        m.beginRecording()
        XCTAssertNotNil(m.journal)
        XCTAssertFalse(m.rateEnabled)
        XCTAssertFalse(m.canSelectPD(.v5))
        m.endRecording()
        XCTAssertEqual(m.recordings.count,1)
        m.changeRate(.s500)
        XCTAssertEqual(s.meter.rates,[.s500])
        XCTAssertFalse(m.canSelectPD(.v5))
        s.meter.emit(.pdStatus(.stabilizing([.v5,.v9],.v9)))
        s.meter.emit(.rate(.s500))
        s.time = 108
        s.sample(108,volts:9)
        try await waitFor { m.rate == .s500 && m.live != nil }
        XCTAssertFalse(m.rateEnabled)
        XCTAssertFalse(m.canArm)
        XCTAssertFalse(m.canSelectPD(.v5))
        s.time = 111
        s.sample(111,volts:9)
        s.meter.emit(.pdStatus(.ready([.v5,.v9],.v9)))
        try await waitFor { m.canSelectPD(.v5) }
        XCTAssertEqual(s.meter.selected,[.v9])
        XCTAssertEqual(s.meter.pdStarts,1)
        XCTAssertTrue(m.rateEnabled)
        XCTAssertTrue(m.canArm)
        XCTAssertEqual(m.cooldown,0)
        m.endPD()
        try await waitFor { !m.pdStatus.active }
        XCTAssertTrue(m.rateEnabled)
        XCTAssertTrue(m.warning)
        XCTAssertFalse(m.mayClear)
        s.time = 112
        s.sample(112,volts:0)
        try await waitFor { m.mayClear }
        XCTAssertTrue(m.warning)
        m.clearWarning()
        XCTAssertFalse(m.warning)
    }

    func testAutomaticScanStillLocksSamplingAndRecordingAcrossRestart() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        m.confirmScan()
        XCTAssertFalse(m.rateEnabled)
        XCTAssertFalse(m.canArm)
        s.meter.emit(.scanSent)
        try await waitFor { !m.pending }
        XCTAssertEqual(m.cooldown,120)
        XCTAssertGreaterThan(s.makeMonitor().cooldown,0)
        s.time = 112
        s.meter.emit(.result(1,true,"PD"))
        s.sample(112)
        try await waitFor { m.live?.time == 112 }
        XCTAssertEqual(m.cooldown,120)
        XCTAssertTrue(m.rateDisabledReason?.render(.chinese).contains("120") == true)
        XCTAssertEqual(m.rateDisabledReason?.render(.english), "Detection lockout · 120 s left")
        m.changeRate(.s500)
        m.beginRecording()
        XCTAssertTrue(s.meter.rates.isEmpty)
        XCTAssertNil(m.journal)
        s.time = 232
        s.sample(232)
        try await waitFor { m.live?.time == 232 }
        XCTAssertTrue(m.warning)
        XCTAssertTrue(m.rateEnabled)
        XCTAssertTrue(m.canArm)
        XCTAssertFalse(m.canScan)
        XCTAssertFalse(m.mayClear)
    }

    func testPersistedWarningAloneDoesNotLockSamplingOrRecording() async throws {
        let s = Session()
        defer { s.finish() }
        s.defaults.set(true,forKey:"scanUnverified")
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        XCTAssertTrue(m.warning)
        XCTAssertNil(m.rateDisabledReason)
        XCTAssertTrue(m.canArm)
        XCTAssertFalse(m.canConnectPD)
        m.configure(RecordingRules(),arm:true)
        XCTAssertFalse(m.rateEnabled)
        XCTAssertNotNil(m.rateDisabledReason)
        m.disarm()
        m.changeRate(.s500)
        XCTAssertEqual(s.meter.rates,[.s500])
        XCTAssertTrue(m.warning)
    }
}

extension MonitorTests {
    func testWaveformResetKeepsIntegrationAndLiveReadings() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        let m = s.monitor
        for t in 100...103 { s.sample(Double(t), amps:1) }
        try await waitFor { m.samples.count == 4 }
        let hz = m.frequency
        m.resetMeasurements(.waveform)
        XCTAssertTrue(m.waveformSamples.isEmpty)
        XCTAssertEqual(m.live?.time,103)
        XCTAssertEqual(m.frequency,hz)
        XCTAssertEqual(m.elapsed,3)
        XCTAssertEqual(m.charge,3/3.6,accuracy:1e-9)
        XCTAssertEqual(m.energy,15/3600,accuracy:1e-9)
        s.sample(104,amps:1)
        try await waitFor { m.live?.time == 104 }
        XCTAssertEqual(m.waveformSamples.map(\.time),[104])
        XCTAssertEqual(m.charge,4/3.6,accuracy:1e-9)
        XCTAssertEqual(m.energy,20/3600,accuracy:1e-9)
        for t in 105...166 { s.sample(Double(t),amps:1) }
        try await waitFor { m.live?.time == 166 }
        XCTAssertEqual(m.waveformSamples.first?.time,106)
        XCTAssertEqual(m.waveformSamples.last?.time,166)
        m.resetMeasurements(.waveform)
        s.meter.emit(.rate(.s500))
        s.sample(167)
        try await waitFor { m.live?.time == 167 }
        XCTAssertEqual(m.waveformSamples.map(\.time),[167])
    }

    func testTotalsResetKeepsTraceAndSkipsPreResetInterval() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        let m = s.monitor
        s.sample(102,amps:2)
        s.sample(103,amps:2)
        try await waitFor { m.samples.count == 2 }
        let revision = m.waveformRevision
        m.resetMeasurements(.totals)
        XCTAssertEqual(m.energy,0)
        XCTAssertEqual(m.charge,0)
        XCTAssertEqual(m.elapsed,1)
        XCTAssertEqual(m.waveformRevision,revision)
        XCTAssertEqual(m.waveformSamples.map(\.time),[102,103])
        s.sample(104,amps:-1)
        s.sample(105,amps:-1)
        try await waitFor { m.live?.time == 105 }
        XCTAssertEqual(m.charge,-1/3.6,accuracy:1e-9)
        XCTAssertEqual(m.energy,-5/3600,accuracy:1e-9)
        XCTAssertEqual(m.elapsed,3)
    }

    func testResetAllPreservesCSVAndPDProtection() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        m.connectPD()
        let state = PDStatus.ready([.v5,.v9],.v5)
        s.meter.emit(.pdStatus(state))
        try await waitFor { m.canArm }
        m.beginRecording()
        let file = try XCTUnwrap(m.journal?.url)
        s.sample(104,amps:0.001)
        try await waitFor { m.recorded == 2 }
        XCTAssertGreaterThan(m.energy,0)
        m.resetMeasurements(.all)
        XCTAssertNil(m.started)
        XCTAssertTrue(m.waveformSamples.isEmpty)
        XCTAssertEqual(m.elapsed,0)
        XCTAssertEqual(m.energy,0)
        XCTAssertEqual(m.charge,0)
        XCTAssertEqual(m.pdStatus,state)
        XCTAssertTrue(m.warning)
        XCTAssertTrue(s.makeMonitor().warning)
        XCTAssertEqual(s.meter.opens,1)
        XCTAssertEqual(s.meter.pdEnds,0)
        XCTAssertTrue(s.meter.selected.isEmpty)
        XCTAssertEqual(m.journal?.url,file)
        s.sample(105,amps:0.002)
        s.sample(106,amps:0.002)
        try await waitFor { m.recorded == 4 }
        XCTAssertEqual(m.started,105)
        XCTAssertEqual(m.elapsed,1)
        XCTAssertEqual(m.charge,0.002/3.6,accuracy:1e-9)
        XCTAssertEqual(m.waveformSamples.map(\.time),[105,106])
        m.endRecording()
        XCTAssertEqual(try Series.read(file).points.map(\.x),[0,1,2,3])
    }
}

extension MonitorTests {
    func testLanguageChangeKeepsRecordingAndWarning() async throws {
        let s = Session()
        defer { s.finish() }
        try await s.start()
        try await s.unloaded()
        let m = s.monitor
        m.warning = true
        m.beginRecording()
        let file = try XCTUnwrap(m.journal?.url)
        let settings = AppStorage(wrappedValue: AppLanguage.chinese, AppLanguage.preferenceKey, store: s.defaults)
        let dashboard = Dashboard(m: m, lang: settings.projectedValue)
        dashboard.lang = .english
        XCTAssertEqual(s.defaults.string(forKey: AppLanguage.preferenceKey), "en")
        s.sample(104, amps: 1)
        try await waitFor { m.live?.time == 104 }
        XCTAssertEqual(m.journal?.url, file)
        XCTAssertTrue(m.warning)
        XCTAssertEqual(s.meter.opens, 1)
        XCTAssertEqual(s.meter.scans, 0)
        XCTAssertEqual(s.meter.pdStarts, 0)
        XCTAssertTrue(s.meter.selected.isEmpty)
        XCTAssertTrue(s.meter.rates.isEmpty)
        m.endRecording()
        XCTAssertEqual(try Series.read(file, channel: .current).count, 2)
    }
}
