import SwiftUI
import MeterCore
import UniformTypeIdentifiers

struct Comparison: Sendable {
    struct Item: Sendable {
        let name: String
        let data: Series
    }
    let channel: Channel
    var items = [Item]()
    var failures = [(file: String, reason: String)]()
    static func load(_ files: [RecordingFile], channel: Channel) throws -> Comparison {
        var result = Comparison(channel: channel)
        for file in files.prefix(4) {
            try Task.checkCancellation()
            do {
                var data = try Series.read(file.url, channel: channel, includeTotals: true)
                let origin = data.points.first?.x ?? 0
                data.points = envelope(data.points, buckets: 1600).map { Point($0.x-origin,$0.y) }
                result.items.append(Item(name:file.relativePath, data:data))
            } catch is CancellationError { throw CancellationError() }
            catch { result.failures.append((file.relativePath, error.localizedDescription)) }
        }
        return result
    }

    @MainActor func pdf(language: AppLanguage = .chinese) throws -> Data {
        guard !items.isEmpty else { throw JournalError.empty }
        let bytes = NSMutableData()
        var box = CGRect(x:0, y:0, width:920, height:640)
        guard let writer = CGDataConsumer(data:bytes),
              let ctx = CGContext(consumer:writer, mediaBox:&box, nil) else { throw CocoaError(.fileWriteUnknown) }
        let view = ReportView(report:self).font(.system(size:12)).padding(24)
            .frame(width:box.width,height:box.height).background(Color.white).environment(\.colorScheme,.light)
            .environment(\.appLanguage,language)
        let renderer = ImageRenderer(content:view)
        ctx.beginPDFPage(nil)
        renderer.render { _, draw in draw(ctx) }
        ctx.endPDFPage()
        ctx.closePDF()
        return bytes as Data
    }
}

struct ReportView: View {
    @Environment(\.appLanguage) private var lang
    let report: Comparison
    private let colors = [Color.navy, .signal, .aqua, .purple]
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(lang.text("VoltScope   /   %@对比  (%@)", lang[report.channel.title], report.channel.unit)).font(.headline)
                Spacer()
                Text(lang["按各自记录起点对齐 · 时间 / s"]).foregroundStyle(Color.muted)
            }
            Canvas { ctx, size in
                let data = report.items.map(\.data)
                guard let low = data.map(\.minimum).min(), let high = data.map(\.maximum).max(),
                      let axis = VerticalScale(low:low,high:high) else { return }
                let time = max(0.001,data.map(\.duration).max() ?? 0)
                let width = max(1,size.width-105), height = max(1,size.height-42)
                func x(_ t:Double) -> Double { 77 + width*t/time }
                func y(_ v:Double) -> Double { 12 + height*(1-axis.fraction(v)) }
                func grid(_ a:CGPoint, _ b:CGPoint) {
                    var path = Path()
                    path.move(to:a); path.addLine(to:b)
                    ctx.stroke(path,with:.color(.edge.opacity(0.55)),lineWidth:0.7)
                }
                for tick in axis.ticks {
                    grid(CGPoint(x:x(0),y:y(tick)),CGPoint(x:x(time),y:y(tick)))
                    ctx.draw(Text(number(tick,axis.digits)).monospacedDigit(),at:CGPoint(x:70,y:y(tick)),anchor:.trailing)
                }
                for i in 0...5 {
                    let t = time * Double(i) / 5
                    grid(CGPoint(x:x(t),y:12),CGPoint(x:x(t),y:12+height))
                    ctx.draw(Text(number(t,time < 1 ? 3 : 1)),at:CGPoint(x:x(t),y:height+26))
                }
                for (i,row) in data.enumerated() {
                    var path = Path()
                    for (n,p) in row.points.enumerated() {
                        let point = CGPoint(x:x(p.x),y:y(p.y))
                        if n == 0 { path.move(to:point) } else { path.addLine(to:point) }
                        if row.points.count == 1 { path.addEllipse(in:CGRect(x:point.x-2,y:point.y-2,width:4,height:4)) }
                    }
                    ctx.stroke(path,with:.color(colors[i]),lineWidth:1.5)
                }
            }.insetBox()
            Grid(alignment:.trailing,horizontalSpacing:10,verticalSpacing:7) {
                GridRow {
                    Text(lang["记录"]).frame(maxWidth:.infinity,alignment:.leading)
                    Text(lang["时长 / s"]); Text(lang["最低"]); Text(lang["均值"]); Text(lang["最高"]); Text("mAh"); Text("Wh")
                }.fontWeight(.semibold)
                ForEach(report.items.indices,id:\.self) { i in
                    let item = report.items[i]
                    let s = item.data
                    GridRow {
                        Text(verbatim:item.name).frame(maxWidth:.infinity,alignment:.leading)
                        Text(number(s.duration,2))
                        Text(number(s.minimum,5)); Text(number(s.mean,5)); Text(number(s.maximum,5))
                        Text(s.milliampHours.map { number($0,3) } ?? "—")
                        Text(s.wattHours.map { number($0,4) } ?? "—")
                    }.foregroundStyle(colors[i])
                }
            }.monospacedDigit().lineLimit(1).truncationMode(.middle).panel(8)
            Text(lang["统计使用全部有效点。电量和能量按相邻样本线性估算，含采样间断。缺少所需列时显示 —。"])
                .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
        }.foregroundStyle(Color.ink)
    }
}

struct ComparisonPage: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State private var selection: Set<URL> = []
    @State private var field: Channel = .power
    @State private var report: Comparison?
    struct Request: Equatable {
        let files: [RecordingFile], field: Channel, revision: Int
    }
    var body: some View {
        let key = Request(files:m.recordings.filter { selection.contains($0.url) }, field:field, revision:m.recordingRevision)
        VStack(spacing:6) {
            HStack {
                Picker(lang["通道"],selection:$field) {
                    ForEach(Channel.allCases) { Text(lang[$0.title]).tag($0) }
                }.frame(width:160)
                Button(lang["刷新"]) { m.refresh(); selection.formIntersection(m.recordings.map(\.url)) }
                Text(lang["最多选择四份记录"]).foregroundStyle(Color.muted)
                Spacer()
                Button(lang["导出 PDF…"]) { export() }.disabled(report?.items.isEmpty != false)
            }.bar()
            HStack(spacing:8) {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(m.recordings,id:\.url) { file in
                            let selected = selection.contains(file.url)
                            Toggle(file.relativePath,isOn:Binding(get:{ selected },set:{ enabled in
                                if enabled { selection.insert(file.url) } else { selection.remove(file.url) }
                            })).toggleStyle(.checkbox).disabled(!selected && selection.count >= 4)
                                .lineLimit(2).help(file.relativePath)
                        }
                    }.padding(8)
                }.frame(width:225).insetBox()
                VStack {
                    if m.recordings.isEmpty {
                        Text(m.archiveError?.render(lang) ?? lang["暂无记录。在实时监测页录制，或前往历史记录页导入表内记录。"])
                    } else if key.files.isEmpty {
                        Text(lang["从左侧选择 1 至 4 份记录。各条曲线将从零秒开始对齐。"])
                    } else if let report {
                        if report.items.isEmpty {
                            Text(lang.text("请选择包含「%@」的 CSV 记录。", lang[field.title])).frame(maxHeight:.infinity)
                        } else { ReportView(report:report) }
                        ForEach(report.failures,id:\.file) { Text($0.file + "  " + lang[$0.reason]).lineLimit(1).foregroundStyle(Color.signal) }
                    } else { ProgressView() }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).panel(10)
            }
        }.padding(6)
        .onAppear {
            m.refresh()
            if let file = m.selectedRecording { selection = [file.url] }
        }
        .task(id:key) {
            report = nil
            let job = Task.detached { try Comparison.load(key.files,channel:key.field) }
            let result = try? await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
            if !Task.isCancelled { report = result }
        }
    }
    private func export() {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "VoltScope-\(lang[report.channel.title]).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try report.pdf(language:lang).write(to:url,options:.atomic) }
        catch { m.error = error.localizedDescription }
    }
}
