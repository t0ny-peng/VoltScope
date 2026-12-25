import SwiftUI
import MeterCore

struct ScanPage: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State private var target: FixedPD?
    @State private var confirmed = false
    @State private var prompt: Action?

    private enum Action: Identifiable {
        case connect, select(FixedPD), scan
        var id: String { title(.chinese) }
        func title(_ lang: AppLanguage) -> String {
            switch self {
            case .connect: lang["连接 PD 并读取档位"]
            case .select(let p): lang.text("调压至 %@ V", p.rawValue)
            case .scan: lang["自动检测所有快充协议"]
            }
        }
    }

    private func allowed(_ action: Action) -> Bool {
        guard confirmed, m.page == .scan else { return false }
        switch action {
        case .connect: return m.canConnectPD
        case .select(let value): return target == value && m.canSelectPD(value)
        case .scan: return m.canScan
        }
    }

    private var statusText: String {
        if m.endingPD { return lang["正在停止 App 控制…"] }
        switch m.pdStatus {
        case .idle:
            if m.canScan && !m.canConnectPD { return lang["需通过 USB 连接 C2 Pro，测量端应接近 0 V 或 5 V。"] }
            return lang["连接后由仪表与充电器协商。空载时可从 0 V 开始。"]
        case .connecting: return lang["正在连接，等待仪表报告 PD 档位…"]
        case .stabilizing(_,let p): return lang.text("等待读数稳定在 %@ V，连续 3 秒空载后开放选档…", p.rawValue)
        case .ready(_,let p):
            if m.requested != nil { return lang.text("切换采样率后将重新核实 %@ V。", p.rawValue) }
            if m.journal != nil || m.armed { return lang.text("已核实 %@ V。请先停止记录或取消自动等待，再调压。", p.rawValue) }
            return lang.text("已核实 %@ V，可记录或切换采样率。换档前请重新勾选空载。", p.rawValue)
        case .selecting(let p): return lang.text("已请求 %@ V，等待仪表应答和电压回读…", p.rawValue)
        case .ended(let reason): return lang[reason]
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label(lang["高压危险 · 必须先拔掉所有受电设备"], systemImage:"exclamationmark.triangle.fill")
                    .font(.title3.bold()).foregroundStyle(Color.signal)
                Spacer()
                Text(lang["实测"]).foregroundStyle(Color.muted)
                Text(m.live.map { "\(number($0.volts,3)) V     \(number($0.amps*1000,2)) mA" } ?? "— V     — mA")
                    .font(.system(size:17,weight:.semibold,design:.monospaced))
            }
            Text(lang["只保留输入端充电器和专用 PC 口的数据线。其他接口必须拔空，高压可能烧毁设备或引发火灾。零电流不能证明已拔空。"])
                .fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Toggle(lang["我已拔掉全部负载，操作期间不会接入设备"],isOn:$confirmed)
                    .toggleStyle(.checkbox).disabled(!canConfirm)
                Spacer()
                Text(m.scanMessage.render(lang)).foregroundStyle(m.canScan ? Color.muted : Color.signal)
            }
        }.panel(12).overlay(Rectangle().stroke(Color.signal.opacity(0.55)))
        .onChange(of:target) { _,_ in resetConfirmation() }
        .onChange(of:m.pdStatus) { _,_ in target = nil; resetConfirmation() }
        .onChange(of:canConfirm) { _,available in if !available { resetConfirmation() } }
        .alert(item:$prompt) { action in
            Alert(title:Text(lang["最后确认 · "] + action.title(lang)),
                  message:Text(lang.text("输出端已完全拔空？%@会改变供电状态，可能产生危险高压。退出 App 或拔掉数据线不能保证断电。", action.title(lang))),
                  primaryButton:.destructive(Text(lang["已拔空，"] + action.title(lang))) {
                      if allowed(action) {
                          switch action {
                          case .connect: m.connectPD()
                          case .select(let value): m.confirmPD(value)
                          case .scan: m.confirmScan()
                          }
                      }
                      resetConfirmation()
                  },secondaryButton:.cancel(Text(lang["取消"])) { resetConfirmation() })
        }
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(lang["PD 手动调压"]).bold()
                Divider()
                Text(statusText).foregroundStyle(m.pdStatus.active ? Color.navy : Color.muted)
                Spacer()
                Button(lang["连接 PD…"]) { prompt = .connect }.disabled(!allowed(.connect))
                Button(lang["退出 PD 控制"]) { m.endPD() }.disabled(!m.pdStatus.active || m.endingPD)
            }.bar()
            HStack(spacing:8) {
                Text(lang["可用固定档"]).bold()
                if m.pdStatus.profiles.isEmpty {
                    Text(m.pdStatus.active ? lang["等待本次连接返回档位"] : lang["尚未连接 PD"]).foregroundStyle(Color.muted)
                }
                ForEach(m.pdStatus.profiles,id:\.self) { p in
                    Button { target = p } label: {
                        Text("\(p.rawValue) V").monospacedDigit().frame(width:45)
                    }.buttonStyle(Classic(selected:target == p)).disabled(!m.canSelectPD(p))
                }
                Spacer()
                Text(target.map { lang.text("待确认  %@ V", $0.rawValue) } ?? lang["未选择"]).bold().foregroundStyle(Color.navy)
                Button(lang["确认调压…"]) { if let target { prompt = .select(target) } }
                    .disabled(target.map { !allowed(.select($0)) } ?? true)
            }.padding(.horizontal,10)
            Text(lang["选择档位不会改变电压。退出仅停止 App 控制，不会自动降压。请在仪表上按返回键退出 PD，断开充电器并确认输出无电压。"])
                .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                .padding(.horizontal,10).padding(.bottom,10)
        }.insetBox()

        if m.warning {
            HStack {
                Text(lang["严禁接入负载。确认仪表已退出触发、充电器已断开、输出无电压后再解除警告。"]).bold()
                Spacer()
                if !m.pdStatus.active {
                    Button(lang["已断电并核实"]) { m.clearWarning() }.disabled(!m.mayClear)
                }
            }.padding(8).foregroundStyle(Color.signal).insetBox(.yellow.opacity(0.22))
        }
        VStack(spacing:0) {
            HStack {
                Text(lang["自动协议检测"]).bold()
                Divider()
                Text(lang["将尝试多种快充电压，不能与 PD 手动调压同时使用。"]).foregroundStyle(Color.muted)
                Spacer()
                Button(lang["自动检测快充协议…"]) { prompt = .scan }.disabled(!allowed(.scan))
            }.bar()
            if m.results.isEmpty {
                if let latest = m.live, !m.waveformSamples.isEmpty {
                    VoltageHistory(samples:m.waveformSamples, end:latest.time).padding(10)
                } else {
                    Text(lang["暂无实时读数或自动检测结果"])
                        .foregroundStyle(Color.muted).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach(m.results) { r in
                            HStack {
                                Image(systemName:r.supported ? "checkmark.circle.fill" : "minus.circle")
                                    .foregroundStyle(r.supported ? Color.aqua : .muted)
                                Text(r.text).textSelection(.enabled)
                                Spacer()
                                Text(r.supported ? lang["支持"] : lang["未检出"]).foregroundStyle(Color.muted)
                            }.padding(5)
                        }
                    }
                }
            }
        }.insetBox()
    }
    private var canConfirm: Bool { m.canScan || (target.map { m.canSelectPD($0) } ?? false) }
    private func resetConfirmation() { confirmed = false; prompt = nil }
}

private struct VoltageHistory: View {
    @Environment(\.appLanguage) private var lang
    let samples: ArraySlice<Reading>
    let end: Double

    var body: some View {
        let data = samples.suffix(from:samples.lastIndex(where:{ $0.time < end-10 }).map { $0+1 } ?? samples.startIndex)
        let low = data.map(\.volts).min() ?? 0
        let high = data.map(\.volts).max() ?? 0
        let top = [6.0,10,15,20,25,50].first { $0 >= high } ?? max(high,50)
        VStack(spacing:4) {
            HStack {
                Text(lang["VBUS / V    最近 10 秒"]).bold().foregroundStyle(Color.navy)
                Spacer()
                Text(lang.text("最低 %@ V     最高 %@ V", number(low,3), number(high,3))).monospacedDigit()
            }
            Canvas { context,size in
                let width = max(1,size.width-65), height = max(1,size.height-36)
                func point(_ t:Double, _ v:Double) -> CGPoint {
                    CGPoint(x:40+width*(1+(t-end)/10),y:10+height*(1-v/top))
                }
                var grid = Path()
                for i in 0...5 {
                    let value = Double(i)*top/5
                    let t = end + Double(i*2-10)
                    let left = point(end-10,value), base = point(t,0)
                    grid.move(to:left); grid.addLine(to:point(end,value))
                    grid.move(to:base); grid.addLine(to:point(t,top))
                    context.draw(Text(number(value,top==6 ? 1 : 0)).monospacedDigit(),
                                 at:CGPoint(x:33,y:left.y),anchor:.trailing)
                    context.draw(Text(i==5 ? lang["现在"] : "\(i*2-10) s"),at:CGPoint(x:base.x,y:base.y+14))
                }
                context.stroke(grid,with:.color(.edge.opacity(0.45)),lineWidth:0.7)
                var trace = Path()
                var last: Double?
                for s in data {
                    let p = point(s.time,s.volts)
                    if let last, s.time-last <= 1.25 { trace.addLine(to:p) }
                    else { trace.move(to:p) }
                    last = s.time
                }
                context.stroke(trace,with:.color(Channel.voltage.tint),lineWidth:1.35)
            }
        }
    }
}
