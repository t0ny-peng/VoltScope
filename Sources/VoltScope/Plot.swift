import SwiftUI
import MeterCore

struct Trace {
    let channel: Channel
    let points: [Point]
}

enum PlotTool: String,CaseIterable {
    case zoom = "框选放大", pan = "平移", measure = "双游标"
    var symbol: String {
        switch self {
        case .zoom: "plus.magnifyingglass"
        case .pan: "hand.raised"
        case .measure: "ruler"
        }
    }
}

struct Scope: View {
    @Environment(\.appLanguage) private var lang
    let traces: [Trace]
    let live: Bool
    @Binding var shown: Set<Channel>
    var waveformRevision = 0
    @State private var frozen: [Trace]?
    @State private var viewport: Span?
    @State private var measurement: Span?
    @State private var initial: Span?
    @State private var selection: Span?
    @State private var tool = PlotTool.zoom
    @State private var seconds = 15.0
    @State private var hoverFraction: Double?
    @State private var editingWindow = false
    @State private var startField = ""
    @State private var endField = ""
    var hover: Double? {
        guard let f = hoverFraction else { return nil }
        let time = range.lowerBound + f * range.width
        guard total.contains(time) else { return nil }
        return time
    }
    @State private var handle = 0
    @State private var grid = true
    @State private var dots = false
    // Reserve separate columns for the channel name and numeric ticks.
    private let left = 128.0, right = 18.0

    var data: [Trace] { frozen ?? traces }
    var source: [Point] { data.first?.points ?? [] }
    var total: Span {
        let end = source.last?.x ?? 0
        let start = source.first?.x ?? 0
        return start...max(start+0.001,end)
    }
    var range: Span {
        if let viewport { return viewport }
        guard live else { return total }
        let left = max(total.lowerBound,total.upperBound-seconds)
        return left...(left+seconds)
    }
    // Allow pre-roll space at the start of a session, even after freezing.
    var domain: Span {
        let all = total
        return all.lowerBound...max(all.upperBound,all.lowerBound+(live ? seconds : 0))
    }
    func hold() {
        if live && frozen == nil { frozen = traces }
        if viewport == nil { viewport = range }
    }
    func reset() {
        viewport = nil; frozen = nil; initial = nil; measurement = nil; selection = nil; hoverFraction = nil
    }
    func zoom(_ factor: Double) {
        hold()
        viewport = range.zoom(around:hover ?? range.lowerBound+range.width/2,factor:factor,within:domain)
        hoverFraction = nil
    }
    func xValue(_ pixel: Double, _ width: Double, _ span: Span) -> Double {
        span.clipped(span.lowerBound + (pixel-left)/max(width-left-right,1)*span.width)
    }

    var body: some View {
        VStack(spacing:4) {
            tools
            HStack(spacing:10) {
                if live {
                    ForEach(Channel.allCases) { c in
                        Toggle(c.code,isOn:Binding(get:{ shown.contains(c) },set:{ active in
                            if active && shown.count < 4 { shown.insert(c) }
                            if !active && shown.count > 1 { shown.remove(c) }
                        })).toggleStyle(.checkbox).foregroundStyle(c.tint)
                            .disabled(shown.contains(c) ? shown.count == 1 : shown.count >= 4)
                            .help(lang["同时显示 1 至 4 条曲线"])
                    }
                    Divider()
                }
                Toggle(lang["网格"],isOn:$grid).toggleStyle(.checkbox)
                Toggle(lang["采样点"],isOn:$dots).toggleStyle(.checkbox)
                Spacer()
                if let hover, let sample = source.nearest(hover) {
                    Text("t = \(number(sample.x,4)) s")
                }
                Text(lang.text("时基  %@ s/格", number(range.width/10, range.width < 1 ? 4 : 2)))
            }.monospacedDigit().frame(height:22).padding(.horizontal,6)
            GeometryReader { geo in
                let width = geo.size.width
                let visible = range
                ScopeCanvas(data:data,range:visible,selection:selection,measure:measurement,hover:hover,
                            grid:grid,dots:dots,left:left,right:right)
                    .background(Color.white).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hoverFraction = (0.0...1.0).clipped((p.x-left)/max(1,width-left-right))
                        case .ended: hoverFraction = nil
                        }
                    }
                    .gesture(DragGesture(minimumDistance:2).onChanged { drag in
                        if initial == nil { hold(); initial = visible }
                        guard let base = initial else { return }
                        let a = xValue(drag.startLocation.x,width,base)
                        let b = xValue(drag.location.x,width,base)
                        let interval = min(a,b)...max(a,b)
                        switch tool {
                        case .pan:
                            viewport = domain.fitting(start:base.lowerBound+a-b,length:base.width)
                        case .zoom: selection = interval
                        case .measure:
                            let p = source.nearest(interval.lowerBound)?.x ?? a
                            let q = source.nearest(interval.upperBound)?.x ?? b
                            measurement = min(p,q)...max(p,q)
                        }
                    }.onEnded { _ in
                        if let selection, selection.width >= 0.001 {
                            viewport = domain.fitting(start:selection.lowerBound,length:selection.width)
                        }
                        initial = nil; selection = nil; hoverFraction = nil
                    })
                    .onTapGesture(count:2) { reset() }
                    .contextMenu {
                        Button(lang["放大两倍"]) { zoom(0.5) }
                        Button(lang["缩小两倍"]) { zoom(2) }
                        Button(lang["显示全部"]) { hold(); viewport = total }
                        Button(lang["清除游标"]) { measurement = nil }
                        Button(live ? lang["返回实时"] : lang["复位"]) { reset() }
                    }
            }.insetBox()
            navigator.frame(height:38).insetBox()
            HStack(spacing:12) {
                Text(lang.text("窗口  %@ – %@ s", number(range.lowerBound,3), number(range.upperBound,3)))
                Text(lang.text("跨度  %@ s", number(range.width,3)))
                Spacer()
                if let m = measurement {
                    Text("A  \(number(m.lowerBound,4))    B  \(number(m.upperBound,4))    Δt  \(number(m.width,4)) s")
                        .foregroundStyle(Color.navy).bold()
                    Button(lang["清除"]) { measurement = nil }
                } else {
                    Text(lang["拖动主图使用所选工具  |  拖动下方概览或两端把手调整窗口  |  双击复位"])
                        .foregroundStyle(Color.muted)
                }
            }.monospacedDigit().frame(height:24).padding(.horizontal,5)
            table
        }
        .onChange(of:shown) { _,_ in reset() }
        .onChange(of:waveformRevision) { _,_ in reset(); editingWindow = false }
    }

    var tools: some View {
        HStack(spacing:4) {
            if live {
                Button { if frozen == nil { hold() } else { reset() } } label: {
                    Label(frozen == nil ? lang["冻结"] : lang["返回实时"],systemImage:frozen == nil ? "pause.fill" : "play.fill")
                }.buttonStyle(Classic(selected:frozen != nil)).keyboardShortcut(" ",modifiers:[])
                Picker(lang["时窗"],selection:$seconds) {
                    ForEach([0.1,0.5,1,2,5,15,30,60],id:\.self) { value in
                        Text(value < 1 ? "\(Int(value*1000)) ms" : "\(Int(value)) s")
                    }
                }.frame(width:122).onChange(of:seconds) { _,_ in reset() }
                Divider().frame(height:20)
            }
            ForEach(PlotTool.allCases,id:\.self) { item in
                Button { tool = item } label: { Label(lang[item.rawValue],systemImage:item.symbol) }
                    .buttonStyle(Classic(selected:tool == item))
            }
            Divider().frame(height:20)
            Button(lang["放大 +"]) { zoom(0.5) }.keyboardShortcut("=",modifiers:.command)
            Button(lang["缩小 −"]) { zoom(2) }.keyboardShortcut("-",modifiers:.command)
            Button(lang["全览"]) { hold(); viewport = total }
            Button(lang["指定窗口…"]) {
                hold()
                startField = number(range.lowerBound,5)
                endField = number(range.upperBound,5)
                editingWindow = true
            }.popover(isPresented:$editingWindow) { windowEditor }
            Button(lang["复位"]) { reset() }.keyboardShortcut("0",modifiers:.command)
            Spacer()
            if measurement != nil {
                Button(lang["放大选区"]) {
                    if let m = measurement { viewport = domain.fitting(start:m.lowerBound,length:m.width) }
                }.disabled(measurement?.width == 0)
            }
            Text(live ? (frozen == nil ? lang["实时"] : lang["冻结"]) : lang["回放"])
                .foregroundStyle(live && frozen == nil ? Color.aqua : Color.signal).bold()
        }.bar()
    }

    var windowEditor: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(lang["指定时间窗口（秒）"]).bold()
            Text(lang["范围  "]+number(domain.lowerBound,5)+" – "+number(domain.upperBound,5)).monospacedDigit()
            HStack { Text(lang["起点"]); TextField(lang["秒"],text:$startField) }
            HStack { Text(lang["终点"]); TextField(lang["秒"],text:$endField) }
            let start = Double(startField) ?? .nan
            let end = Double(endField) ?? .nan
            let valid = start >= domain.lowerBound-0.00001 && end <= domain.upperBound+0.00001 && end-start >= 0.000999
            HStack {
                Button(lang["取消"]) { editingWindow = false }
                Spacer()
                Button(lang["应用"]) {
                    guard valid else { return }
                    viewport = domain.fitting(start:start,length:end-start)
                    measurement = nil
                    editingWindow = false
                }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.textFieldStyle(.roundedBorder).padding(14).frame(width:265)
    }

    var navigator: some View {
        GeometryReader { geo in
            let width = max(1,geo.size.width-4)
            let full = domain
            let visible = range
            let x1 = 2 + (visible.lowerBound-full.lowerBound)/full.width*width
            let x2 = 2 + (visible.upperBound-full.lowerBound)/full.width*width
            Canvas { ctx, size in
                let points = envelope(source,buckets:Int(width/2))
                if let stats = TraceStats(points[...]) {
                    var path = Path()
                    for (i,p) in points.enumerated() {
                        let x = 2+(p.x-full.lowerBound)/full.width*width
                        let y = size.height/2 - (p.y-(stats.low+stats.high)/2)/max(1e-8,stats.high-stats.low)*(size.height-10)
                        if i == 0 { path.move(to:CGPoint(x:x,y:y)) } else { path.addLine(to:CGPoint(x:x,y:y)) }
                    }
                    ctx.stroke(path,with:.color(.navy),lineWidth:1)
                }
                let box = CGRect(x:x1,y:1,width:max(1,x2-x1),height:size.height-2)
                ctx.fill(Path(box),with:.color(.blue.opacity(0.13)))
                ctx.stroke(Path(box),with:.color(.navy),lineWidth:1)
                for x in [x1,x2] {
                    ctx.fill(Path(CGRect(x:x-3,y:5,width:6,height:size.height-10)),with:.color(.navy))
                }
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { g in
                if initial == nil {
                    hold(); initial = visible
                    let x = g.startLocation.x
                    if abs(x-x1) < 8 { handle = -1 }
                    else if abs(x-x2) < 8 { handle = 1 }
                    else if x < x1 || x > x2 { handle = 2 }
                    else { handle = 0 }
                }
                guard let base = initial else { return }
                let x = full.lowerBound + (g.location.x-2)/width*full.width
                let limit = min(base.width,max(0.001,full.width*0.002))
                switch handle {
                case -1: viewport = full.clipped(min(x,base.upperBound-limit))...base.upperBound
                case 1: viewport = base.lowerBound...full.clipped(max(x,base.lowerBound+limit))
                case 2: viewport = full.fitting(start:x-base.width/2,length:base.width)
                default: viewport = full.fitting(start:base.lowerBound+g.translation.width/width*full.width,length:base.width)
                }
            }.onEnded { _ in initial = nil })
        }
    }

    func cell(_ text:String,_ color:Color = .ink) -> some View {
        Text(text).lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(color)
            .frame(maxWidth:.infinity,alignment:.trailing).padding(.horizontal,7)
            .overlay(alignment:.trailing) { Color.edge.opacity(0.45).frame(width:1) }
    }
    var table: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                ForEach([measurement == nil ? lang["窗口统计"] : lang["选区统计"],lang["光标读数"],lang["最小值"],lang["最大值"],lang["平均值"],lang["峰峰值"],lang["游标 A"],lang["游标 B"],"B − A"],id:\.self) {
                    cell($0)
                }
            }.fontWeight(.semibold).frame(height:22).background(Color.stripe)
            ForEach(data,id:\.channel) { trace in
                let values = trace.points
                let stats = TraceStats(values.slice(measurement ?? range))
                let a = measurement.flatMap { values.nearest($0.lowerBound)?.y }
                let b = measurement.flatMap { values.nearest($0.upperBound)?.y }
                HStack(spacing:0) {
                    cell(trace.channel.code+" ("+trace.channel.unit+")",trace.channel.tint).bold()
                    cell(hover.flatMap { values.nearest($0) }.map { number($0.y,5) } ?? "—",trace.channel.tint)
                    cell(stats.map { number($0.low,5) } ?? "—")
                    cell(stats.map { number($0.high,5) } ?? "—")
                    cell(stats.map { number($0.mean,5) } ?? "—")
                    cell(stats.map { number($0.high-$0.low,5) } ?? "—")
                    cell(a.map { number($0,5) } ?? "—")
                    cell(b.map { number($0,5) } ?? "—")
                    cell(a.flatMap { av in b.map { number($0-av,5) } } ?? "—")
                }.monospacedDigit().frame(height:21).overlay(alignment:.top) { Divider() }
            }
        }.insetBox()
    }
}
