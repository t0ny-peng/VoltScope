import SwiftUI
import MeterCore
import UniformTypeIdentifiers

struct Archive: View {
    @ObservedObject var m: Monitor
    @State var url: URL?
    @State var series: Series?
    @State var selected: Channel?
    @State var message = "读取中…"

    var body: some View {
        VStack(spacing:6) {
            if m.recordings.isEmpty {
                ContentUnavailableView("还没有已完成的记录", systemImage: "chart.xyaxis.line",
                    description: Text("在实时监测中选择通道并开始记录。停止后即可在这里查看曲线。"))
            } else {
                HStack {
                    Picker("记录", selection: $url) {
                        ForEach(m.recordings, id: \.self) { file in
                            Text(file.deletingPathExtension().lastPathComponent).tag(Optional(file))
                        }
                    }.frame(maxWidth: 345)
                    Spacer()
                    Button("在访达中显示") {
                        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("导出 CSV…") { export() }
                }.bar()
                .onAppear { if url == nil { url = m.recordings.first } }
                .onChange(of: url) { _, _ in selected = nil }
                .onChange(of: m.recordings) { _, list in url = list.first }
                .task(id: (url?.path ?? "")+(selected?.rawValue ?? "")) {
                    guard let url else { return }
                    let field = selected
                    message = "读取中…"
                    series = nil
                    let job = Task.detached { try Series.read(url,channel:field) }
                    do {
                        let values = try await withTaskCancellationHandler(operation: { try await job.value },
                                                                           onCancel: { job.cancel() })
                        if !Task.isCancelled { series = values }
                    } catch { if !Task.isCancelled { message = error.localizedDescription } }
                }
                if let s = series, let c = selected ?? s.channels.first {
                    HStack {
                        Picker("通道", selection: Binding(get: { c }, set: { selected = $0 })) {
                            ForEach(s.channels) { Text($0.title).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 390)
                        Spacer()
                        Text("\(s.count) 点   ·   \(duration(s.duration))").foregroundStyle(Color.muted)
                    }
                    Scope(traces:[Trace(channel:c,points:s.points)],live:false,shown:.constant([c]))
                        .id((url?.path ?? "")+c.rawValue)
                    HStack {
                        if s.points.count < s.count { Text("概览保留极值，游标及窗口统计基于概览点").foregroundStyle(Color.signal) }
                        Spacer()
                        Text("全程最低  \(number(s.minimum,5)) \(c.unit)")
                        Text("平均  \(number(s.mean,5)) \(c.unit)")
                        Text("最高  \(number(s.maximum,5)) \(c.unit)")
                    }.monospacedDigit().foregroundStyle(c.tint).panel(5)
                } else {
                    Text(message).frame(maxWidth: .infinity,maxHeight: .infinity)
                }
            }
        }.padding(6)
    }

    func export() {
        guard let url else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = url.lastPathComponent
        guard panel.runModal() == .OK, let to = panel.url, to != url else { return }
        do { try Data(contentsOf:url,options:.mappedIfSafe).write(to:to,options:.atomic) }
        catch { m.error = error.localizedDescription }
    }
}
