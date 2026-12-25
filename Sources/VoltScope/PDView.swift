import SwiftUI
import MeterCore

struct PacketLog {
    struct Row: Identifiable {
        let id: Int
        let packet: PDPacket
        let time: Double
        let detail: String
    }
    private(set) var cable: Accessory?, provider: Accessory?
    var hz = 0
    private(set) var total = 0, errors = 0
    private(set) var profiles = [UInt32]()
    private(set) var requested: Int?
    private(set) var rows = [Row]()
    mutating func append(_ p: PDPacket) {
        total += 1
        if let identity = Accessory(identity:p) {
            if identity.cable { cable = identity } else { provider = identity }
        }
        var detail = p.hex
        if !p.valid { errors += 1; detail = "CRC / EOP 错误  " + detail }
        else if p.sop == "SOP", !p.extended, !p.words.isEmpty {
            if p.type == 1 {
                profiles = p.words
                requested = nil
                detail = profiles.map(PDPacket.profile).joined(separator: " · ")
            } else if let index = p.requestedIndex, let word = p.words.first {
                requested = index
                detail = "请求 #\(index)"
                if index > 0 && index <= profiles.count {
                    let profile = profiles[index-1]
                    if profile >> 30 == 0 {
                        detail += "  " + PDPacket.profile(profile) + String(format:" · 工作 %.2f A",Double(word >> 10 & 1023)/100)
                    } else if profile >> 28 == 12 {
                        detail += String(format:"  PPS %.2f V  %.2f A",Double(word >> 9 & 2047)*0.02,Double(word & 127)*0.05)
                    }
                }
            }
        }
        if rows.count >= 5000 { rows.removeFirst(500) }
        rows.append(Row(id:total, packet:p, time:Double(p.sample)/Double(max(1,hz)), detail:detail))
    }
}

struct PDView: View {
    @ObservedObject var m: Monitor
    @State private var hideAck = true
    @State private var selected: Int?
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Button(m.capturePending ? "等待仪表…" : m.captureHz == 0 ? "开始监听" : "停止监听") {
                    if !m.capturing { selected = nil }
                    m.toggleCapture()
                }.disabled(m.capturePending || (!m.capturing && !m.canReadOffline))
                Toggle("隐藏 GoodCRC", isOn: $hideAck)
                Spacer()
                Text("收到 \(m.pdLog.total) 包 · 异常 \(m.pdLog.errors) · 最近 5000 包")
                Text(m.captureHz > 0 ? "\(m.captureHz) Hz" : "已停止").foregroundStyle(Color.navy)
            }.bar()
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("供电档位 PDO").bold()
                    if m.pdLog.profiles.isEmpty {
                        Text("等待 Source_Capabilities 报文。若协商已完成，可能看不到此前的档位。")
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    ForEach(m.pdLog.profiles.indices, id: \.self) { i in
                        Text("#\(i+1)   \(PDPacket.profile(m.pdLog.profiles[i]))")
                            .foregroundStyle(i+1 == m.pdLog.requested ? Color.aqua : Color.ink)
                    }
                    Spacer()
                    Text("绿色标记最近请求的档位，不代表已经供电。监听仅支持 USB，期间暂停录制和调档操作。")
                        .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                }.frame(width:220,alignment:.leading).panel(9)
                VStack(spacing:4) {
                    HStack {
                        Text("时间 / s").frame(width:88)
                        Text("类型").frame(width:52)
                        Text("消息").frame(width:160)
                        Text("内容").frame(maxWidth:.infinity,alignment:.leading)
                    }.bar()
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(m.pdLog.rows) { row in
                                if !hideAck || row.packet.title != "GoodCRC" || !row.packet.valid {
                                    HStack {
                                        Text(number(row.time,6)).frame(width:88)
                                        Text(row.packet.sop).frame(width:52)
                                        Text(row.packet.title).frame(width:160)
                                        Text(row.detail).frame(maxWidth:.infinity,alignment:.leading)
                                    }.monospacedDigit().lineLimit(1).padding(.vertical,4)
                                        .foregroundStyle(row.packet.valid ? Color.ink : Color.signal)
                                        .background(selected == row.id ? Color.stripe : .white)
                                        .contentShape(Rectangle()).onTapGesture { selected = row.id }
                                }
                            }
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity).insetBox()
                    if let row = m.pdLog.rows.first(where: { $0.id == selected }) {
                        Text("#\(row.id) · ID \(row.packet.id) · \(row.packet.title) · \(row.packet.hex)\n\(row.detail)")
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).panel(8)
                    } else {
                        Text("被动监听 CC 通信，不请求电压。点击报文查看详情。").foregroundStyle(Color.muted)
                    }
                }
            }
        }.padding(6)
    }
}
