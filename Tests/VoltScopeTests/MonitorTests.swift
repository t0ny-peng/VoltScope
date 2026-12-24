import XCTest
@testable import MeterCore
@testable import VoltScope

private final class SimulatedMeter: MeterTransport {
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
        XCTAssertEqual(s.monitor.recordings.map(\.lastPathComponent), [file.lastPathComponent])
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
        XCTAssertEqual(s.monitor.recordings.map(\.lastPathComponent), [file.lastPathComponent])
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
