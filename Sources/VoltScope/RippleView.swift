import SwiftUI
import Combine
import MeterCore
import UniformTypeIdentifiers

struct RippleView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    // Keep a single publisher while high-rate measurements invalidate body.
    @State private var refreshTimer = Timer.publish(every:0.3,on:.main,in:.common).autoconnect()
    @State private var limit = 1024
    @State private var frozen: [Point]?
    @State private var fileName: String?
    @State private var loading = false
    @State private var snapshot: Ripple?
    @State private var message = "等待电压数据…"
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Picker(lang["分析窗口"],selection:$limit) {
                    ForEach([64,128,256,512,1024,2048,4096,8192],id:\.self) { Text(lang.text("%@ 点", $0)).tag($0) }
                }.frame(width:176).onChange(of:limit) { _,_ in update() }
                Button(frozen == nil ? lang["冻结"] : lang["返回实时"]) {
                    if frozen == nil { frozen = samples } else { frozen = nil; fileName = nil }
                    update()
                }.disabled(loading || (frozen == nil && m.live == nil))
                Button(lang["读取 CSV…"]) { load() }.disabled(loading)
                Text(fileName ?? (frozen == nil ? lang["实时电压"] : lang["冻结快照"])).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let s = snapshot { Text(lang.text("%@ 点 · 估计 %@ SPS · Δf %@ Hz", s.millivolts.count, number(s.rate,1), number(s.resolution,3))) }
            }.bar()
            if let s = snapshot, !loading {
                HStack(spacing:14) {
                    Text(lang.text("直流 %@ V", number(s.mean,5)))
                    Text(lang.text("峰峰值 %@ mV", number(s.peakToPeak,3))).bold()
                    Text(lang.text("交流 RMS %@ mV", number(s.rms,3)))
                    Text(lang["主峰 "] + (s.peakHz.map { number($0,2)+" Hz" } ?? "—"))
                    Spacer()
                    Text(lang.text("每 %@ 点 Vpp  均值 %@ / 最大 %@ mV", s.blockSize, number(s.meanBlock,2), number(s.maxBlock,2)))
                }.monospacedDigit().panel(6)
                RippleGraph(title:lang["交流分量 / mV"],values:s.millivolts,end:1000*Double(s.millivolts.count-1)/s.rate,unit:"ms",color:.navy)
                RippleGraph(title:lang["幅度谱 / mV"],values:s.spectrum,end:s.rate/2,unit:"Hz",color:.aqua)
            } else {
                Text(loading ? lang["读取中…"] : lang[message]).frame(maxWidth:.infinity,maxHeight:.infinity).panel(6)
            }
            Text(lang["按末尾可用的整段样本计算，频谱采用 Hann 窗，按平均采样间隔估算。普通 USB 采样最高 1000 SPS，无法显示表内 2 MSa/s 专用纹波。采样抖动、混叠会影响结果。"])
                .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
        }.padding(6).onAppear { update() }
        .onChange(of:m.waveformRevision) { _,_ in
            guard fileName == nil else { return }
            frozen = nil
            update()
        }
        .onReceive(refreshTimer) { _ in
            if frozen == nil && !loading { update() }
        }
    }
    private var samples: [Point] {
        m.live == nil ? [] : m.waveformSamples.suffix(8192).map { Point($0.time,$0.volts) }
    }
    private func update() {
        snapshot = Ripple(frozen ?? samples,limit:limit)
        if snapshot == nil { message = "需至少 16 个连续电压点。请检查连接、等待采集或减小分析窗口。" }
    }
    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let data = try await Task.detached { try Series.read(url,channel:.voltage,tailLimit:8192) }.value
                frozen = data.points
                fileName = url.lastPathComponent
                update()
            } catch { m.error = error.localizedDescription }
        }
    }
}

private struct RippleGraph: View {
    let title: String
    let values: [Double]
    let end: Double
    let unit: String
    let color: Color
    var body: some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).foregroundStyle(color).bold()
            Canvas { ctx,size in
                guard let lo = values.min(), let hi = values.max(),
                      let axis = VerticalScale(low: unit == "Hz" ? 0 : lo,high:hi) else { return }
                let w = max(1,size.width-128), h = max(1,size.height-40)
                for tick in axis.ticks {
                    let y = 10 + (1-axis.fraction(tick))*h
                    ctx.draw(Text(number(tick,axis.digits)).monospacedDigit(),at:CGPoint(x:69,y:y),anchor:.trailing)
                    ctx.fill(Path(CGRect(x:76,y:y,width:w,height:0.7)),with:.color(.edge.opacity(0.6)))
                }
                for i in 0...5 {
                    let t = end*Double(i)/5
                    ctx.draw(Text(number(t,end < 10 ? 3 : 1)+" "+unit),at:CGPoint(x:76+w*Double(i)/5,y:h+24))
                }
                var curve = Path()
                for (i,v) in values.enumerated() {
                    let p = CGPoint(x:76+w*Double(i)/Double(values.count-1),y:10+h*(1-axis.fraction(v)))
                    if i == 0 { curve.move(to:p) } else { curve.addLine(to:p) }
                }
                ctx.stroke(curve,with:.color(color),lineWidth:1.2)
            }
        }.panel(6)
    }
}
