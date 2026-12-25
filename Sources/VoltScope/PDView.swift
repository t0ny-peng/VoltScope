import SwiftUI
import MeterCore

struct PacketLog {
    struct Row: Identifiable {
        let id: Int
        let packet: PDPacket
        let time: Double
        // Capture the profile at the time of the request, so old packets
        // can be displayed in either language after profiles change.
        let requestedProfile: UInt32?

        func detail(_ lang: AppLanguage) -> String {
            let p = packet
            guard p.valid else { return lang["CRC / EOP 错误  "] + p.hex }
            guard p.sop == "SOP", !p.extended, !p.words.isEmpty else { return p.hex }
            if p.type == 1 {
                return p.words.map { lang.profile($0) }.joined(separator: " · ")
            }
            guard let index = p.requestedIndex, let word = p.words.first else { return p.hex }
            var text = lang.text("请求 #%@", index)
            if let profile = requestedProfile {
                if profile >> 30 == 0 {
                    text += "  " + lang.profile(profile) + " · " + lang["工作"]
                    text += String(format:" %.2f A",Double(word >> 10 & 1023)/100)
                } else if profile >> 28 == 12 {
                    text += String(format:"  PPS %.2f V  %.2f A",Double(word >> 9 & 2047)*0.02,Double(word & 127)*0.05)
                }
            }
            return text
        }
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
        var profile: UInt32?
        if !p.valid { errors += 1 }
        else if p.sop == "SOP", !p.extended, !p.words.isEmpty {
            if p.type == 1 {
                profiles = p.words
                requested = nil
            } else if let index = p.requestedIndex {
                requested = index
                if index > 0 && index <= profiles.count { profile = profiles[index-1] }
            }
        }
        if rows.count >= 5000 { rows.removeFirst(500) }
        rows.append(Row(id:total, packet:p, time:Double(p.sample)/Double(max(1,hz)), requestedProfile:profile))
    }
}

struct PDView: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State private var hideAck = true
    @State private var selected: Int?
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Button(m.capturePending ? lang["等待仪表…"] : m.captureHz == 0 ? lang["开始监听"] : lang["停止监听"]) {
                    if !m.capturing { selected = nil }
                    m.toggleCapture()
                }.disabled(m.capturePending || (!m.capturing && !m.canReadOffline))
                Toggle(lang["隐藏 GoodCRC"], isOn: $hideAck)
                Spacer()
                Text(lang.text("收到 %@ 包 · 异常 %@ · 最近 5000 包", m.pdLog.total, m.pdLog.errors))
                Text(m.captureHz > 0 ? "\(m.captureHz) Hz" : lang["已停止"]).foregroundStyle(Color.navy)
            }.bar()
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(lang["供电档位 PDO"]).bold()
                    if m.pdLog.profiles.isEmpty {
                        Text(lang["等待 Source_Capabilities 报文。若协商已完成，可能看不到此前的档位。"])
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    ForEach(m.pdLog.profiles.indices, id: \.self) { i in
                        Text("#\(i+1)   \(lang.profile(m.pdLog.profiles[i]))")
                            .foregroundStyle(i+1 == m.pdLog.requested ? Color.aqua : Color.ink)
                    }
                    Spacer()
                    Text(lang["绿色标记最近请求的档位，不代表已经供电。监听仅支持 USB，期间暂停录制和调档操作。"])
                        .foregroundStyle(Color.muted).fixedSize(horizontal:false,vertical:true)
                }.frame(width:220,alignment:.leading).panel(9)
                VStack(spacing:4) {
                    HStack {
                        Text(lang["时间 / s"]).frame(width:88)
                        Text(lang["类型"]).frame(width:52)
                        Text(lang["消息"]).frame(width:160)
                        Text(lang["内容"]).frame(maxWidth:.infinity,alignment:.leading)
                    }.bar()
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(m.pdLog.rows) { row in
                                if !hideAck || row.packet.title != "GoodCRC" || !row.packet.valid {
                                    HStack {
                                        Text(number(row.time,6)).frame(width:88)
                                        Text(row.packet.sop).frame(width:52)
                                        Text(row.packet.title).frame(width:160)
                                        Text(row.detail(lang)).frame(maxWidth:.infinity,alignment:.leading)
                                    }.monospacedDigit().lineLimit(1).padding(.vertical,4)
                                        .foregroundStyle(row.packet.valid ? Color.ink : Color.signal)
                                        .background(selected == row.id ? Color.stripe : .white)
                                        .contentShape(Rectangle()).onTapGesture { selected = row.id }
                                }
                            }
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity).insetBox()
                    if let row = m.pdLog.rows.first(where: { $0.id == selected }) {
                        Text("#\(row.id) · ID \(row.packet.id) · \(row.packet.title) · \(row.packet.hex)\n\(row.detail(lang))")
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).panel(8)
                    } else {
                        Text(lang["被动监听 CC 通信，不请求电压。点击报文查看详情。"]).foregroundStyle(Color.muted)
                    }
                }
            }
        }.padding(6)
    }
}
