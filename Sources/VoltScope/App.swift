import SwiftUI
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
    @StateObject var monitor = Monitor()
    var body: some Scene {
        Window("VoltScope  —  C2 电源测试与记录系统", id: "meter") {
            Dashboard(m:monitor).frame(minWidth:1040,minHeight:706).preferredColorScheme(.light)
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
            CommandMenu("视图") {
                Button("实时监测") { monitor.page = .live }.keyboardShortcut("1")
                Button("历史记录") { monitor.page = .history }.keyboardShortcut("2")
                Button("协议检测") { monitor.page = .scan }.keyboardShortcut("3")
                Button("PD 分析") { monitor.page = .pd }.keyboardShortcut("4")
                Button("对比报告") { monitor.page = .compare }.keyboardShortcut("5")
                Button("工具") { monitor.page = .accessories }.keyboardShortcut("6")
                Button("纹波") { monitor.page = .ripple }.keyboardShortcut("7")
            }
        }
    }
}

struct Dashboard: View {
    @ObservedObject var m: Monitor
    @StateObject private var bluetooth = BluetoothList()
    @State private var showDevices = false
    @State private var showRules = false
    @State private var selecting = false
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                ForEach(Page.allCases,id:\.self) { page in
                    Button { m.page = page } label: {
                        Label(page.rawValue,systemImage:page.symbol).fontWeight(m.page == page ? .bold : .regular)
                    }.buttonStyle(Classic(selected:m.page == page))
                }
                Spacer()
                if m.capturing { Button("PD 抓包中…") { m.page = .pd } }
                if let link = m.link { Text(link.label).foregroundStyle(Color.muted) }
                Button("设备管理…") { showDevices = true }
                    .sheet(isPresented: $showDevices) { DevicesPanel(m: m, list: bluetooth) }
            }.bar()
            HStack(spacing: 6) {
                Button { m.link == nil ? m.connect() : m.disconnect() } label: {
                    Label(m.link == nil ? "连接 USB" : "断开",systemImage:"cable.connector")
                }.disabled(m.scanning || m.requested != nil)
                Text(m.link is BluetoothLink ? "蓝牙轮询" : "采样率")
                Picker("采样率", selection: Binding<SampleRate?>(get:{ m.requested ?? m.rate },set:{ if let r = $0 { m.changeRate(r) } })) {
                    if m.rate == nil { Text(m.link is BluetoothLink ? "自动" : "—").tag(nil as SampleRate?) }
                    ForEach(m.link?.sampleRates ?? [],id:\.self) { r in Text("\(r.rawValue) SPS").tag(Optional(r)) }
                }.labelsHidden().frame(width:105).disabled(!m.rateEnabled)
                    .help("更改仪表采样率。切换时短暂停流并清空实时缓冲，记录或协议检测期间锁定。")
                Spacer()
                if m.armed && m.journal == nil {
                    Button("取消自动等待") { m.disarm() }
                } else if m.journal == nil {
                    Button("记录规则…") { showRules = true }
                        .sheet(isPresented: $showRules) { RulesPanel(m: m) }
                    Button { selecting = true } label: {
                        Label("记录通道 (\(m.channels.count))",systemImage:"checklist")
                    }.popover(isPresented:$selecting) { channelPicker }
                    Button { m.beginRecording() } label: {
                        HStack(spacing:5) { Circle().fill(Color.signal).frame(width:10,height:10); Text("开始记录") }
                    }.disabled(!m.canArm || m.page != .live)
                } else {
                    Text("\(duration(m.recordingTime))  \(m.recorded) 点").foregroundStyle(Color.signal).monospacedDigit()
                    Button { m.endRecording() } label: { Label("停止记录",systemImage:"stop.fill") }
                }
            }.bar()
            if m.warning && m.page != .scan {
                Button { m.page = .scan } label: {
                    Label("可能仍有高压，严禁接入负载。请前往协议检测页检查。",systemImage:"exclamationmark.triangle.fill")
                        .foregroundStyle(Color.signal).bold().frame(maxWidth:.infinity).padding(5)
                }.buttonStyle(.plain).background(.yellow.opacity(0.3))
            }
            if let message = m.alarmText {
                Label(message, systemImage: "bell.fill").foregroundStyle(Color.signal).bold()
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
                Text(m.requested == nil ? m.status : "切换采样率…").lineLimit(1).help(m.status)
                Divider()
                Text("\(m.name)   \(m.firmware.isEmpty ? "" : "FW " + m.firmware)   \(m.link?.label ?? "")")
                Divider()
                Text("实测 " + (m.frequency.map { number($0,1) } ?? "—") + " SPS")
                Divider()
                Text("运行 " + duration(m.elapsed))
                Spacer()
                Text(number(m.charge,3)+" mAh")
                Divider()
                Text(number(m.energy,5)+" Wh")
            }.monospacedDigit().frame(height:23).padding(.horizontal,9)
        }
        .font(.system(size:12)).foregroundStyle(Color.ink).background(Color.chrome)
        .buttonStyle(Classic()).controlSize(.small)
        .onReceive(Timer.publish(every:0.5,on:.main,in:.common).autoconnect()) { _ in m.clock = ProcessInfo.processInfo.systemUptime }
        .alert("VoltScope",isPresented:Binding(get:{ m.error != nil },set:{ if !$0 { m.error = nil } })) {
            Button("确定") { m.error = nil }
        } message: { Text(m.error ?? "") }
    }
    var channelPicker: some View {
        VStack(alignment:.leading,spacing:9) {
            Text("CSV 记录通道").bold()
            ForEach(Channel.allCases) { c in
                Toggle("\(c.title) (\(c.unit))",isOn:Binding(get:{ m.channels.contains(c) },set:{ flag in
                    if flag { m.channels.insert(c) } else { m.channels.remove(c) }
                })).toggleStyle(.checkbox)
            }
            Button("确定") { selecting = false }.disabled(m.channels.isEmpty)
        }.padding(15).frame(width:190)
    }
}

struct LiveView: View {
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
                                Text(c.code+"    "+c.title).bold()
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
                    }.buttonStyle(.plain).help("单独显示此通道，再点一次显示三条主曲线")
                    Divider()
                }
                VStack(spacing:5) {
                    HStack { field(.dp); field(.dm) }
                    HStack { field(.cc1); field(.cc2) }
                    HStack { Text("协议").bold(); Spacer(); Text(m.passive).lineLimit(1).help(m.passive) }
                }.frame(width:274).padding(.horizontal,12)
            }.frame(height:75).insetBox()
            if let start = m.started, !m.samples.isEmpty {
                let samples = m.samples
                let traces = Channel.allCases.filter(shown.contains).map { c in
                    Trace(channel:c,points:samples.map { Point($0.time-start,$0[c]) })
                }
                Scope(traces:traces,live:true,shown:$shown)
                    .id(m.rate?.rawValue ?? 0)
            } else {
                VStack(spacing:8) {
                    Text(m.status).font(.headline)
                    if m.link == nil { Text("将测试仪 PC USB 口连接至 Mac，或在右上角「设备管理」中搜索蓝牙仪表。") }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).insetBox()
            }
        }.padding(6)
    }
    func field(_ c: Channel) -> some View {
        HStack(spacing:4) {
            Text(c.title).bold()
            Spacer()
            Text(m.live.map { number($0[c],3)+" V" } ?? "—").font(.system(size:12,design:.monospaced))
        }.frame(maxWidth:.infinity).padding(.horizontal,3)
    }
}
