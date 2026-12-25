import SwiftUI
import MeterCore

struct ScanPage: View {
    @ObservedObject var m: Monitor
    @State private var confirmed = false
    @State private var showAlert = false
    @State private var target: FixedPD?
    private var ready: Bool { target == nil ? m.canScan : m.canTrigger }
    private var action: String { target.map { "请求 PD \($0.rawValue) V" } ?? "自动检测快充协议" }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("高压危险 · 必须先拔掉所有受电设备", systemImage: "exclamationmark.triangle.fill")
                .font(.title2.bold()).foregroundStyle(Color.signal)
            Text("自动检测和手动调压可能切换快充电压，可能烧毁手机、电脑或其他负载，甚至引发火灾。")
                .font(.headline)
            Text("仅保留输入端的待测充电器，以及专用 PC USB 口到 Mac 的数据线。输出端必须完全空置。即使电流显示为零，也无法证明设备已拔掉。")
                .fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Text(m.live.map { "\(number($0.volts, 3)) V   ·   \(number($0.amps*1000,2)) mA" } ?? "— V   ·   — mA")
                    .monospacedDigit().bold()
                Spacer()
                Text(m.scanMessage).foregroundStyle(m.canScan ? Color.muted : Color.signal)
            }
            HStack {
                Picker("操作",selection:$target) {
                    Text("自动检测").tag(nil as FixedPD?)
                    ForEach(FixedPD.allCases,id:\.self) { p in
                        Text("PD 固定 \(p.rawValue) V").tag(Optional(p))
                    }
                }.frame(width:176).disabled(m.scanning || m.warning)
                Toggle("我已拔掉所有负载，并确认检测期间不会接入设备", isOn: $confirmed)
                    .toggleStyle(.checkbox).disabled(!ready)
                Spacer()
                Button(action + "…") { showAlert = true }
                    .buttonStyle(Classic()).tint(.red)
                    .disabled(!confirmed || !ready)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).panel()
        .overlay(Rectangle().stroke(Color.signal.opacity(0.55)))
        .onChange(of: target) { _,_ in confirmed = false; showAlert = false }
        .onChange(of: ready) { _, ready in if !ready { confirmed = false; showAlert = false } }
        .alert("最后确认：输出端已完全拔空？", isPresented: $showAlert) {
            Button("取消", role: .cancel) { confirmed = false }
            Button("已拔空，" + action, role: .destructive) {
                if confirmed && ready {
                    if let target { m.confirmPD(target) } else { m.confirmScan() }
                }
                confirmed = false
            }.disabled(!ready || !confirmed)
        } message: {
            Text("\(action)可能产生危险高压并烧毁设备。启动后，退出应用或断开数据线都不能保证终止检测。请观察表端状态，结束后断开充电器并确认输出无电压，再接入负载。")
        }
        if m.warning {
            HStack {
                Text("请勿接负载！计时结束不代表安全。请检查表端，确认检测结束、断开充电器并核实输出已无电压。")
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Color.signal)
                Spacer()
                Button("已断电并核实") { m.clearWarning() }.disabled(!m.mayClear)
            }
        }
        VStack(alignment:.leading,spacing:12) {
            Text("测试仪返回的结果").font(.headline)
            if let message = m.manualMessage { Text(message).bold().foregroundStyle(Color.signal) }
            if target != nil { Text("仅适用于 USB 连接的 C2 Pro，需 4–5.5 V 空载。仅在确认支持该固定档后请求一次。不会自动恢复至 5 V。") }
            if m.results.isEmpty {
                Text(m.warning ? "尚无结果，请以测试仪显示为准。" : "等待手动启动。进入此页不会触发检测。")
                    .foregroundStyle(Color.muted).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach(m.results) { r in
                            HStack {
                                Image(systemName:r.supported ? "checkmark.circle.fill" : "minus.circle")
                                    .foregroundStyle(r.supported ? Color.aqua : .muted)
                                Text(r.text).textSelection(.enabled)
                                Spacer()
                                Text(r.supported ? "支持" : "未检出").foregroundStyle(Color.muted)
                            }.padding(.vertical,4)
                        }
                    }
                }
            }
        }.panel()
    }
}
