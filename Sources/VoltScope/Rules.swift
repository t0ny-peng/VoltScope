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
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var config = RecordingRules()
    private var valid: Bool { config.start.valid && config.stop.valid && config.alarm.valid }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang["记录与告警规则"]).font(.headline)
            Text(lang["连续满足条件后执行。自动启停只控制本次 CSV，停止或断开后需要重新布防。"])
            editor(lang["开始"], $config.start)
            editor(lang["停止"], $config.stop)
            Divider()
            Toggle(lang["启用窗口告警并记录事件"], isOn: $config.alertEnabled)
            editor(lang["告警"], $config.alarm)
            Text(lang["最近事件"]).bold()
            ScrollView {
                VStack(alignment: .leading) {
                    if m.events.isEmpty { Text(lang["暂无事件"]).foregroundStyle(Color.muted) }
                    ForEach(m.events.indices, id: \.self) { Text(m.events[$0].render(lang)) }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.frame(height: 100).panel(6)
            HStack {
                Button(lang["取消"]) { dismiss() }.keyboardShortcut(.cancelAction)
                if !valid { Text(lang["请检查阈值及持续时间（0–3600 秒）"]).foregroundStyle(Color.signal) }
                Spacer()
                Button(lang["保存规则"]) { m.configure(config, arm: false); dismiss() }.disabled(!valid)
                Button(lang["保存并等待自动记录"]) { m.configure(config, arm: true); dismiss() }
                    .disabled(!valid || !m.canArm)
            }
        }.padding(16).frame(width: 680).background(Color.chrome).onAppear { config = m.rules }
    }
    private func editor(_ title: String, _ rule: Binding<Rule>) -> some View {
        HStack {
            Text(title).bold()
            Picker("", selection: rule.field) {
                ForEach(Channel.primary) { Text(lang[$0.title]).tag($0.rawValue) }
            }.labelsHidden().frame(width: 94)
            Picker("", selection: rule.above) { Text(lang["高于"]).tag(true); Text(lang["低于"]).tag(false) }
                .labelsHidden().frame(width: 85)
            TextField(lang["阈值"], value: rule.threshold, format: .number).frame(width: 90)
            Text(rule.wrappedValue.channel.unit).frame(width: 20)
            Spacer()
            Text(lang["持续"])
            TextField(lang["秒"], value: rule.delay, format: .number).frame(width: 70)
            Text(lang["秒"])
        }
    }
}

struct OfflinePanel: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(lang["从仪表导入离线记录"]).font(.headline)
            Text(lang["请先在表上停止记录。读取期间暂停实时采集，保留仪表原件。"])
            Text(m.offlineMessage.render(lang)).foregroundStyle(Color.navy)
            ForEach(m.slots) { slot in
                HStack {
                    Text(lang.text("槽位 %@", slot.id+1)).bold()
                    Text(lang.text("%@ 点 · %@ ms · %@ mAh · %@ Wh", slot.count, slot.intervalMS, number(slot.mAh,2), number(slot.Wh,3)))
                    Spacer()
                    Button(lang["导入"]) { m.readOffline(slot) }.disabled(!m.canReadOffline)
                }.panel(8)
            }
            HStack {
                Button(lang["读取槽位"]) { m.readOffline(nil) }.disabled(!m.canReadOffline)
                Spacer()
                Button(lang["完成"]) { dismiss() }
            }
            Text(lang["需使用 USB 连接，停止录制、自动等待和协议检测后读取。仅导入电压、电流和计算功率。"])
                .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 580).background(Color.chrome)
    }
}
