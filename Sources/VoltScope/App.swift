import SwiftUI
import Combine
import MeterCore

extension Color {
    static let chrome = Color(red:0.925,green:0.928,blue:0.918)
    static let edge = Color(red:0.61,green:0.64,blue:0.67)
    static let ink = Color(red:0.08,green:0.16,blue:0.27)
    static let muted = Color(red:0.24,green:0.28,blue:0.33)
    static let navy = Color(red:0.08,green:0.25,blue:0.48)
    static let aqua = Color(red:0.02,green:0.42,blue:0.20)
    static let signal = Color(red:0.72,green:0.10,blue:0.06)
    static let stripe = Color(red:0.88,green:0.91,blue:0.95)
}

extension Channel {
    var tint: Color {
        switch self {
        case .voltage: Color(red:0.03,green:0.26,blue:0.72)
        case .current: Color.signal
        case .power: Color.aqua
        case .dp, .cc1: Color.purple
        default: Color.brown
        }
    }
    var code: String {
        switch self {
        case .voltage: "VBUS"
        case .current: "IBUS"
        case .power: "PWR"
        default: title
        }
    }
}

extension View {
    func insetBox(_ bg: Color = .white) -> some View {
        background(bg).overlay(Rectangle().strokeBorder(Color.edge))
            .overlay(alignment:.top) { Color.black.opacity(0.1).frame(height:1).padding(.top,1) }
    }
    func panel(_ padding: CGFloat = 14) -> some View { self.padding(padding).insetBox() }
    func bar() -> some View {
        padding(.horizontal,8).frame(height:33)
            .background(LinearGradient(colors:[.white,Color.chrome],startPoint:.top,endPoint:.bottom))
            .overlay(alignment:.bottom) { Color.edge.frame(height:1) }
    }
}

struct Classic: ButtonStyle {
    var selected = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let active = selected || configuration.isPressed
        return configuration.label.padding(.horizontal,8).frame(height:23)
            .foregroundStyle(active ? Color.navy : Color.ink)
            .background(LinearGradient(colors:active ? [Color.edge.opacity(0.4),Color.stripe] : [.white,Color.chrome],
                                       startPoint:.top,endPoint:.bottom))
            .overlay(Rectangle().strokeBorder(active ? Color.navy : Color.edge))
            .opacity(enabled ? 1 : 0.45).contentShape(Rectangle())
    }
}

@main struct VoltScopeApp: App {
    @AppStorage(AppLanguage.preferenceKey) private var lang = AppLanguage.preferred()
    @StateObject var monitor = Monitor()
    var body: some Scene {
        Window(lang["VoltScope  —  C2 电源测试与记录系统"], id: "meter") {
            Dashboard(m:monitor, lang:$lang)
                .frame(minWidth:1040,minHeight:706).preferredColorScheme(.light)
                .onAppear {
                    NSApplication.shared.setActivationPolicy(.regular)
                    NSApplication.shared.activate(ignoringOtherApps:true)
                    monitor.connect()
                }
                .onDisappear { monitor.disconnect() }
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in
                    monitor.disconnect()
                }
        }
        .defaultSize(width:1240,height:820).windowResizability(.contentMinSize)
        .commands {
            CommandMenu(lang["视图"]) {
                Button(lang["实时监测"]) { monitor.page = .live }.keyboardShortcut("1")
                Button(lang["历史记录"]) { monitor.page = .history }.keyboardShortcut("2")
                Button(lang["协议检测"]) { monitor.page = .scan }.keyboardShortcut("3")
                Button(lang["PD 分析"]) { monitor.page = .pd }.keyboardShortcut("4")
                Button(lang["对比报告"]) { monitor.page = .compare }.keyboardShortcut("5")
                Button(lang["工具"]) { monitor.page = .accessories }.keyboardShortcut("6")
                Button(lang["纹波"]) { monitor.page = .ripple }.keyboardShortcut("7")
            }
        }
    }
}

struct Dashboard: View {
    @ObservedObject var m: Monitor
    @Binding var lang: AppLanguage
    @StateObject private var bluetooth = BluetoothList()
    @State private var clockTimer = Timer.publish(every:0.5,on:.main,in:.common).autoconnect()
    @State private var showDevices = false
    @State private var showRules = false
    @State private var selecting = false
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                ForEach(Page.allCases,id:\.self) { page in
                    Button { m.page = page } label: {
                        Label(lang[page.rawValue],systemImage:page.symbol).fontWeight(m.page == page ? .bold : .regular)
                    }.buttonStyle(Classic(selected:m.page == page))
                }
                Spacer()
                if m.capturing { Button(lang["PD 抓包中…"]) { m.page = .pd } }
                if let link = m.link { Text(lang[link.label]).foregroundStyle(Color.muted) }
                Button(lang["设备管理…"]) { showDevices = true }
                    .sheet(isPresented: $showDevices) { DevicesPanel(m: m, list: bluetooth) }
                Menu {
                    Picker(lang["语言"], selection: $lang) {
                        ForEach(AppLanguage.allCases, id: \.self) { option in
                            Text(verbatim: option.name).tag(option)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Label(lang == .english ? "EN" : "中", systemImage: "globe")
                }
                .fixedSize()
                .help("English / 简体中文")
                .accessibilityLabel("Language / 语言")
            }.bar()
            HStack(spacing: 6) {
                Button { m.link == nil ? m.connect() : m.disconnect() } label: {
                    Label(m.link == nil ? lang["连接 USB"] : lang["断开"],systemImage:"cable.connector")
                }.disabled(m.scanning || m.pdStatus.active || m.requested != nil)
                Text(m.link is BluetoothLink ? lang["蓝牙轮询"] : lang["采样率"])
                Picker(lang["采样率"], selection: Binding<SampleRate?>(get:{ m.requested ?? m.rate },set:{ if let r = $0 { m.changeRate(r) } })) {
                    if m.rate == nil { Text(m.link is BluetoothLink ? lang["自动"] : "—").tag(nil as SampleRate?) }
                    ForEach(m.link?.sampleRates ?? [],id:\.self) { r in Text("\(r.rawValue) SPS").tag(Optional(r)) }
                }.labelsHidden().frame(width:105).disabled(!m.rateEnabled)
                    .help(m.rateDisabledReason?.render(lang) ?? lang["切换时会短暂停流并清空实时图。手动 PD 会重新核实电压，期间不能调压。"])
                Divider().frame(height:18)
                Menu(lang["清零"]) {
                    Button(lang["全部清零（波形、运行时间、mAh 和 Wh）"]) { m.resetMeasurements(.all) }
                    Divider()
                    Button(lang["仅清空实时波形"]) { m.resetMeasurements(.waveform) }
                    Button(lang["仅清零 mAh 和 Wh"]) { m.resetMeasurements(.totals) }
                }
                .fixedSize().disabled(m.started == nil && m.charge == 0 && m.energy == 0)
                .help(lang["清零仅影响当前测量。仪表连接、PD 控制、正在写入的 CSV 和历史记录均保留。"])
                if let reason = m.rateDisabledReason?.render(lang) {
                    Text(reason).foregroundStyle(Color.muted).lineLimit(1)
                        .truncationMode(.tail).help(reason)
                }
                Spacer()
                if m.armed && m.journal == nil {
                    Button(lang["取消自动等待"]) { m.disarm() }
                } else if m.journal == nil {
                    Button(lang["记录规则…"]) { showRules = true }
                        .sheet(isPresented: $showRules) { RulesPanel(m: m) }
                    Button { selecting = true } label: {
                        Label(lang.text("记录通道 (%@)", m.channels.count),systemImage:"checklist")
                    }.popover(isPresented:$selecting) { channelPicker }
                    Button { m.beginRecording() } label: {
                        HStack(spacing:5) { Circle().fill(Color.signal).frame(width:10,height:10); Text(lang["开始记录"]) }
                    }.disabled(!m.canArm || (m.page != .live && m.page != .scan))
                    .help(m.recordingDisabledReason?.render(lang) ?? lang["可在实时监测或协议检测页开始记录。记录期间不能更改采样率或电压档位。"])
                } else {
                    Text(lang.text("%@  %@ 点", duration(m.recordingTime), m.recorded)).foregroundStyle(Color.signal).monospacedDigit()
                    Button { m.endRecording() } label: { Label(lang["停止记录"],systemImage:"stop.fill") }
                }
            }.bar()
            if m.warning && m.page != .scan {
                Button { m.page = .scan } label: {
                    Label(lang["可能仍有高压，严禁接入负载。请前往协议检测页检查。"],systemImage:"exclamationmark.triangle.fill")
                        .foregroundStyle(Color.signal).bold().frame(maxWidth:.infinity).padding(5)
                }.buttonStyle(.plain).background(.yellow.opacity(0.3))
            }
            if let message = m.alarmText {
                Label(message.render(lang), systemImage: "bell.fill").foregroundStyle(Color.signal).bold()
                    .frame(maxWidth: .infinity).padding(4).background(Color.orange.opacity(0.2))
            }
            switch m.page {
            case .ripple: RippleView(m:m)
            case .accessories: AccessoryView(m: m)
            case .compare: ComparisonPage(m: m)
            case .pd: PDView(m: m)
            case .live: LiveView(m:m)
            case .history: Archive(m:m)
            case .scan: VStack(spacing:8) { ScanPage(m:m) }.padding(10)
            }
            Divider()
            HStack(spacing:10) {
                Circle().fill(m.live == nil ? Color.orange : .aqua).frame(width:9,height:9)
                Text(m.requested == nil ? lang.status(m.status) : lang["切换采样率…"]).lineLimit(1).help(lang.status(m.status))
                Divider()
                Text("\(m.name)   \(m.firmware.isEmpty ? "" : "FW " + m.firmware)   \(lang[m.link?.label ?? ""])")
                Divider()
                Text(lang["实测 "] + (m.frequency.map { number($0,1) } ?? "—") + " SPS")
                Divider()
                Text(lang["运行 "] + duration(m.elapsed))
                Spacer()
                Text(number(m.charge,3)+" mAh")
                Divider()
                Text(number(m.energy,5)+" Wh")
            }.monospacedDigit().frame(height:23).padding(.horizontal,9)
        }
        .environment(\.appLanguage,lang)
        .environment(\.locale,Locale(identifier:lang.rawValue))
        .font(.system(size:12)).foregroundStyle(Color.ink).background(Color.chrome)
        .buttonStyle(Classic()).controlSize(.small)
        .onReceive(clockTimer) { _ in m.clock = ProcessInfo.processInfo.systemUptime }
        .alert("VoltScope",isPresented:Binding(get:{ m.error != nil },set:{ if !$0 { m.error = nil } })) {
            Button(lang["确定"]) { m.error = nil }
        } message: { Text(lang[m.error ?? ""]) }
    }
    var channelPicker: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(lang["CSV 记录通道"]).bold()
            ForEach(Channel.allCases) { c in
                Toggle("\(lang[c.title]) (\(c.unit))",isOn:Binding(get:{ m.channels.contains(c) },set:{ flag in
                    if flag { m.channels.insert(c) } else { m.channels.remove(c) }
                })).toggleStyle(.checkbox)
            }
            Button(lang["确定"]) { selecting = false }.disabled(m.channels.isEmpty)
        }.padding(15).frame(width:190)
    }
}

struct LiveView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State var shown = Set(Channel.primary)
    var body: some View {
        VStack(spacing:5) {
            HStack(spacing:0) {
                ForEach(Channel.primary) { c in
                    Button {
                        shown = shown == [c] ? Set(Channel.primary) : [c]
                    } label: {
                        VStack(alignment:.leading,spacing:2) {
                            HStack {
                                Text(c.code+"    "+lang[c.title]).bold()
                                Spacer()
                                Image(systemName:shown.contains(c) ? "waveform.path" : "minus")
                            }
                            HStack(alignment:.firstTextBaseline,spacing:6) {
                                Text(m.live.map { number($0[c],5) } ?? "—")
                                    .font(.system(size:29,weight:.semibold,design:.monospaced)).minimumScaleFactor(0.65).lineLimit(1)
                                Text(c.unit).font(.system(size:17,weight:.bold))
                            }
                        }.foregroundStyle(c.tint).padding(.horizontal,12).frame(maxWidth:.infinity,maxHeight:.infinity)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(lang["单独显示此通道，再点一次显示三条主曲线"])
                    Divider()
                }
                VStack(spacing:5) {
                    HStack { field(.dp); field(.dm) }
                    HStack { field(.cc1); field(.cc2) }
                    HStack { Text(lang["协议"]).bold(); Spacer(); Text(lang[m.passive]).lineLimit(1).help(lang[m.passive]) }
                }.frame(width:274).padding(.horizontal,12)
            }.frame(height:75).insetBox()
            if let start = m.started, !m.waveformSamples.isEmpty {
                let samples = m.waveformSamples
                let traces = Channel.allCases.filter(shown.contains).map { c in
                    Trace(channel:c,points:samples.map { Point($0.time-start,$0[c]) })
                }
                Scope(traces:traces,live:true,shown:$shown,waveformRevision:m.waveformRevision)
                    .id(m.rate?.rawValue ?? 0)
            } else {
                VStack(spacing:8) {
                    Text(lang.status(m.status)).font(.headline).multilineTextAlignment(.center)
                    if m.link == nil { Text(lang["将测试仪 PC USB 口连接至 Mac，或在右上角「设备管理」中搜索蓝牙仪表。"]) }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).insetBox()
            }
        }.padding(6)
    }
    func field(_ c: Channel) -> some View {
        HStack(spacing:4) {
            Text(lang[c.title]).bold()
            Spacer()
            Text(m.live.map { number($0[c],3)+" V" } ?? "—").font(.system(size:12,design:.monospaced))
        }.frame(maxWidth:.infinity).padding(.horizontal,3)
    }
}
