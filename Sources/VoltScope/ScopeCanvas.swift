import SwiftUI
import MeterCore

struct ScopeCanvas: View {
    @Environment(\.appLanguage) private var lang
    let data: [Trace]
    let range: Span
    let selection, measure: Span?
    let hover: Double?
    let grid, dots: Bool
    let left, right: Double

    var body: some View {
        Canvas { context,size in
            draw(&context,size)
        }.accessibilityLabel(lang["波形图，时间单位秒，各通道纵轴独立缩放"])
    }

    func draw(_ ctx: inout GraphicsContext,_ size: CGSize) {
        let width = max(1,size.width-left-right)
        let height = max(1,size.height-24)
        let row = height/Double(max(1,data.count))
        let navy = Color.navy
        let faint = Color(red:0.81,green:0.84,blue:0.87)
        func x(_ t: Double) -> Double { left + (t-range.lowerBound)/max(1e-10,range.width)*width }
        func label(_ s: String,_ px:Double,_ py:Double,_ color:Color = .muted,_ anchor:UnitPoint = .center) {
            let text = Text(s).font(.system(size:11,design:.monospaced)).foregroundColor(color)
            ctx.draw(text,at:CGPoint(x:px,y:py),anchor:anchor)
        }
        func rule(_ x1:Double,_ y1:Double,_ x2:Double,_ y2:Double,_ color:Color,_ dashed:Bool = false) {
            var path = Path()
            path.move(to:CGPoint(x:x1,y:y1)); path.addLine(to:CGPoint(x:x2,y:y2))
            ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:0.75,dash:dashed ? [2,3] : []))
        }
        ctx.fill(Path(CGRect(x:0,y:0,width:left-1,height:height)),with:.color(Color.stripe.opacity(0.3)))
        for i in 0...10 {
            let px = left+width*Double(i)/10
            let t = range.lowerBound+range.width*Double(i)/10
            if i == 0 || i == 10 || grid { rule(px,0,px,height,i == 0 || i == 10 ? .edge : faint) }
            rule(px,height,px,height+4,.muted)
            if width > 900 || i % 2 == 0 {
                label(number(t,range.width < 0.1 ? 4 : range.width < 2 ? 3 : 2),px,height+13,.muted,i==10 ? .trailing : .center)
            }
        }
        label("t / s",left/2,height+13,navy)
        if let interval = selection ?? measure {
            let x1 = x(range.clipped(interval.lowerBound))
            let x2 = x(range.clipped(interval.upperBound))
            ctx.fill(Path(CGRect(x:x1,y:0,width:x2-x1,height:height)),
                     with:.color(selection == nil ? .yellow.opacity(0.19) : .blue.opacity(0.16)))
        }
        for (index,trace) in data.enumerated() {
            let start = row*Double(index)
            let pad = min(10,row*0.13)
            let top = start+pad, h = max(1,row-2*pad)
            let c = trace.channel
            let visible = trace.points.slice(range)
            let points = envelope(Array(visible),buckets:Int(width))
            rule(0,start+row,size.width,start+row,.edge)
            label(c.code+"/"+c.unit,6,top+h/2,c.tint,.leading)
            guard let stats = TraceStats(points[...]) else {
                label(lang["此区间无采样点"],left+width/2,top+h/2); continue
            }
            guard let scale = VerticalScale(low: stats.low, high: stats.high) else {
                label(lang["数值超出绘图范围"],left+width/2,top+h/2); continue
            }
            func y(_ value: Double) -> Double { top + h * (1 - scale.fraction(value)) }
            func pos(_ p:Point) -> CGPoint {
                CGPoint(x:x(p.x),y:y(p.y))
            }
            let divisions = scale.ticks.count - 1
            let spacing = h / Double(divisions)
            let origin = scale.ticks.firstIndex(of: 0) ?? 0
            let labelStride = max(1, Int(ceil(14 / spacing)))
            for (j, value) in scale.ticks.enumerated() {
                let py = y(value)
                let edge = j == 0 || j == divisions
                if grid { rule(left,py,left+width,py,value == 0 ? .edge : faint,!edge && value != 0) }
                rule(left-4,py,left,py,.muted)
                let fits = min(j, divisions - j) >= labelStride
                if edge || (fits && (j - origin).isMultiple(of: labelStride)) {
                    label(number(value,scale.digits),left-8,py,.muted,.trailing)
                }
            }
            var line = Path()
            for (i,p) in points.enumerated() {
                let point = pos(p)
                if i == 0 || (p.x-points[i-1].x > 2 && points.count == visible.count) {
                    line.move(to:point)
                } else { line.addLine(to:point) }
                if (dots && points.count < Int(width)) || points.count == 1 {
                    ctx.fill(Path(CGRect(x:point.x-1.8,y:point.y-1.8,width:3.6,height:3.6)),with:.color(c.tint))
                }
            }
            ctx.stroke(line,with:.color(c.tint),style:StrokeStyle(lineWidth:1.35,lineJoin:.round))
            if let hover, let p = trace.points.nearest(hover), range.contains(p.x) {
                let point = pos(p)
                ctx.fill(Path(ellipseIn:CGRect(x:point.x-3,y:point.y-3,width:6,height:6)),with:.color(c.tint))
                let px = point.x > left+width-110 ? point.x-55 : point.x+55
                let py = point.y > top+h/2 ? point.y-12 : point.y+12
                let box = CGRect(x:px-47,y:py-9,width:94,height:18)
                ctx.fill(Path(box),with:.color(.white))
                ctx.stroke(Path(box),with:.color(c.tint),lineWidth:0.75)
                label(number(p.y,5)+" "+c.unit,px,py,c.tint)
            }
        }
        if let hover { rule(x(hover),0,x(hover),height,.muted,true) }
        if let m = selection ?? measure {
            for (name,t) in [("A",m.lowerBound),("B",m.upperBound)] where range.contains(t) {
                let px = x(t)
                rule(px,0,px,height,navy)
                let tag = CGRect(x:px-7,y:0,width:14,height:15)
                ctx.fill(Path(tag),with:.color(navy))
                label(name,px,7,.white)
            }
        }
    }
}
