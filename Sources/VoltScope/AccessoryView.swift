import SwiftUI
import MeterCore
import IOKit.ps
import Vision
import UniformTypeIdentifiers

enum BenchTool: String, CaseIterable {
    case cable = "E-Marker", adapter = "充电器信息", resistance = "线阻估算"
}

struct AccessoryView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State private var tool = BenchTool.cable
    @State private var adapter = ""
    @State private var reveal = false
    @State private var imageText = ""
    @State private var noTextFound = false
    @State private var busy = false
    @State private var first = LoadPoint(volts:0,amps:0)
    @State private var second = LoadPoint(volts:0,amps:0)
    @State private var baseline: Double?

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker(lang["工具"],selection:$tool) {
                    ForEach(BenchTool.allCases,id:\.self) { Text(lang[$0.rawValue]).tag($0) }
                }.pickerStyle(.segmented).frame(width:420)
                Spacer()
                Button(lang["识别仪表照片…"]) { readDisplay() }.disabled(busy)
                Button(lang["清除照片文字"]) { imageText = ""; noTextFound = false }.disabled(busy || (imageText.isEmpty && !noTextFound))
            }.bar()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if tool == .resistance { resistance }
                    else {
                        identity
                        if tool == .adapter {
                            HStack {
                                Text(lang["Mac 当前电源适配器"]).font(.headline)
                                Spacer()
                                Toggle(lang["显示序列号"],isOn:$reveal)
                                    .onChange(of:reveal) { _,_ in adapter = "" }
                                Button(lang["读取 Mac 电源信息"]) { adapter = Self.readAdapter(reveal) }.disabled(m.warning)
                            }
                            Text(lang["系统电源信息可能来自另一只充电器。只有当前为 Mac 供电且系统提供的字段才会显示。"])
                            Text(lang[adapter]).monospacedDigit().textSelection(.enabled)
                        }
                    }
                    Divider()
                    Text(lang["仪表屏幕文字"]).font(.headline)
                    Text(lang["可选择 C2 自带工具结果页的清晰照片，在本机识别序列号、线缆规格等原文。请与表端核对。照片和文字不会写入记录。"])
                    if busy { ProgressView() }
                    Text(noTextFound ? lang["未识别到文字，请换一张正面照片。"] : imageText.isEmpty ? lang["未选择照片"] : imageText).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(8).insetBox(Color.stripe.opacity(0.4))
                }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).insetBox()
        }.padding(6)
    }

    var identity: some View {
        let item = tool == .cable ? m.pdLog.cable : m.pdLog.provider
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(lang["最近一次 PD 抓包 · Discover Identity"]).font(.headline)
                Spacer()
                Button(lang["前往 PD 分析"]) { m.page = .pd }
            }
            if let item {
                Text(item.specification(localize: { lang[$0] })).font(.title3.bold()).foregroundStyle(Color.navy)
                Text(String(format:"VID  %04X      PID  %04X      bcdDevice  %04X",item.vendor,item.product,item.revision))
                    .monospaced().textSelection(.enabled)
            } else {
                Text(lang["暂无对应身份报文。只有抓到完整的身份应答时才能解析，未抓到不表示线缆没有芯片。"])
            }
            Text(lang["信息来自最近一次监听，拔换线缆后需重新抓包。声明的规格不代表实测性能或真伪。"]).foregroundStyle(Color.muted)
        }
    }

    var resistance: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(lang["两点压降法 · 估算回路电阻"]).font(.headline)
            Text(lang["使用同一电源、同一电压档的两组稳定读数。可手动输入或取最近 1 秒均值。电流差需至少 0.1 A。自动调压或线损补偿会影响结果。"])
            point(lang["读数 A"], $first)
            point(lang["读数 B"], $second)
            if let r = first.resistance(to:second) {
                HStack {
                    Text(lang.text("回路 %@ mΩ", number(r*1000,2))).font(.headline)
                    Button(lang["设为参考回路"]) { baseline = r }
                    if let baseline {
                        Text(lang.text("参考 %@ mΩ", number(baseline*1000,2)))
                        Text(r >= baseline ? lang.text("增量 %@ mΩ", number((r-baseline)*1000,2)) : lang["低于参考，请复测"])
                        Button(lang["清除参考"]) { self.baseline = nil }
                    }
                }
            } else { Text(lang["等待读数，或两组读数不适合计算。"]).foregroundStyle(Color.muted) }
            Text(lang["结果包含电源、接触和线缆阻抗。用无待测线的参考回路作基准，两次结果的差可估算额外线阻。本页不操作负载或切换电压。"])
        }
    }
    private func point(_ name: String, _ input: Binding<LoadPoint>) -> some View {
        HStack {
            Text(name).bold()
            TextField(lang["电压"],value:Binding(get:{ input.wrappedValue.volts },set:{
                input.wrappedValue = LoadPoint(volts:$0,amps:input.wrappedValue.amps)
            }),format:.number.precision(.fractionLength(0...5))).frame(width:106)
            Text("V")
            TextField(lang["电流"],value:Binding(get:{ input.wrappedValue.amps },set:{
                input.wrappedValue = LoadPoint(volts:input.wrappedValue.volts,amps:$0)
            }),format:.number.precision(.fractionLength(0...5))).frame(width:106)
            Text("A")
            Button(lang["取当前均值"]) {
                guard let live = m.live else { return }
                let samples = m.samples.suffix(max(20, m.rate?.rawValue ?? 20) + 5).filter { $0.time >= live.time - 1 }
                guard !samples.isEmpty else { return }
                let n = Double(samples.count)
                input.wrappedValue = LoadPoint(volts:samples.reduce(0) { $0+$1.volts } / n,
                                               amps:samples.reduce(0) { $0+$1.amps } / n)
            }.disabled(m.live == nil || m.warning || m.scanning)
        }
    }
    static func readAdapter(_ serial: Bool) -> String {
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String:Any] else {
            return "macOS 没有提供外接适配器信息。"
        }
        var keys = ["Name","Manufacturer","Watts","Voltage","Current","AdapterID","AdapterRevision","FirmwareVersion","HardwareVersion"]
        if serial { keys += ["SerialNumber","USBSerialNumber"] }
        let fields = keys.compactMap { key in details[key].map { "\(key)   \($0)" } }
        return fields.isEmpty ? "没有可用字段。" : fields.joined(separator:"\n")
    }
    private func readDisplay() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            imageText = await Task.detached {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US","zh-Hans"]
                request.usesLanguageCorrection = false
                do {
                    try VNImageRequestHandler(url:url).perform([request])
                    let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                    return lines.joined(separator:"\n")
                } catch { return error.localizedDescription }
            }.value
            noTextFound = imageText.isEmpty
        }
    }
}
