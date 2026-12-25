import SwiftUI
import MeterCore

struct Rule: Equatable, Codable {
    var field = Channel.current.rawValue
    var above = true
    var threshold = 0.1
    var delay = 2.0
    var channel: Channel { Channel(rawValue: field) ?? .current }
    var valid: Bool { threshold.isFinite && (0...3600).contains(delay) }
}

struct RuleTimer {
    private var since: Double?
    private var last: Double?
    mutating func matches(_ rule: Rule, _ sample: Reading) -> Bool {
        if let last, sample.time - last >= 2 || sample.time < last { since = nil }
        last = sample.time
        let value = sample[rule.channel]
        if !rule.valid || !(rule.above ? value > rule.threshold : value < rule.threshold) {
            since = nil
            return false
        }
        since = since ?? sample.time
        return sample.time - (since ?? sample.time) >= rule.delay
    }
}

struct RecordingRules: Equatable, Codable {
    var start = Rule()
    var stop = Rule(above: false, threshold: 0.05, delay: 30)
    var alarm = Rule(field: Channel.power.rawValue, threshold: 65, delay: 1)
    var alertEnabled = false
}

struct RulesPanel: View {
    @ObservedObject var m: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var config = RecordingRules()
    private var valid: Bool { config.start.valid && config.stop.valid && config.alarm.valid }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("记录与告警规则").font(.headline)
            Text("连续满足条件后执行。自动启停只控制本次 CSV，停止或断开后需要重新布防。")
            editor("开始", $config.start)
            editor("停止", $config.stop)
            Divider()
            Toggle("启用窗口告警并记录事件", isOn: $config.alertEnabled)
            editor("告警", $config.alarm)
            Text("最近事件").bold()
            ScrollView {
                VStack(alignment: .leading) {
                    if m.events.isEmpty { Text("暂无事件").foregroundStyle(Color.muted) }
                    ForEach(m.events.indices, id: \.self) { Text(m.events[$0]) }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(height: 100).panel(6)
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if !valid { Text("请检查阈值及持续时间（0–3600 秒）").foregroundStyle(Color.signal) }
                Spacer()
                Button("保存规则") { m.configure(config, arm: false); dismiss() }.disabled(!valid)
                Button("保存并等待自动记录") { m.configure(config, arm: true); dismiss() }
                    .disabled(!valid || !m.canArm)
            }
        }.padding(16).frame(width: 620).background(Color.chrome).onAppear { config = m.rules }
    }
    private func editor(_ title: String, _ rule: Binding<Rule>) -> some View {
        HStack {
            Text(title).bold()
            Picker("", selection: rule.field) {
                ForEach(Channel.primary) { Text($0.title).tag($0.rawValue) }
            }.labelsHidden().frame(width: 94)
            Picker("", selection: rule.above) { Text("高于").tag(true); Text("低于").tag(false) }
                .labelsHidden().frame(width: 85)
            TextField("阈值", value: rule.threshold, format: .number).frame(width: 90)
            Text(rule.wrappedValue.channel.unit).frame(width: 20)
            Spacer()
            Text("持续")
            TextField("秒", value: rule.delay, format: .number).frame(width: 70)
            Text("秒")
        }
    }
}

struct OfflinePanel: View {
    @ObservedObject var m: Monitor
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("从仪表导入离线记录").font(.headline)
            Text("请先在表上停止记录。读取期间暂停实时采集，保留仪表原件。")
            Text(m.offlineMessage).foregroundStyle(Color.navy)
            ForEach(m.slots) { slot in
                HStack {
                    Text("槽位 \(slot.id+1)").bold()
                    Text("\(slot.count) 点 · \(slot.intervalMS) ms · \(number(slot.mAh,2)) mAh · \(number(slot.Wh,3)) Wh")
                    Spacer()
                    Button("导入") { m.readOffline(slot) }.disabled(!m.canReadOffline)
                }.panel(8)
            }
            HStack {
                Button("读取槽位") { m.readOffline(nil) }.disabled(!m.canReadOffline)
                Spacer()
                Button("完成") { dismiss() }
            }
            Text("需使用 USB 连接，停止录制、自动等待和协议检测后读取。仅导入电压、电流和计算功率。")
                .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 520).background(Color.chrome)
    }
}
