import SwiftUI
import MeterCore
import UniformTypeIdentifiers

struct Archive: View {
    @Environment(\.appLanguage) private var lang
    @ObservedObject var m: Monitor
    @State private var offline = false
    @State private var deletionTarget: RecordingFile?

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Picker(lang["记录"], selection: $m.selectedRecording) {
                    if m.recordings.isEmpty { Text(lang["无记录"]).tag(nil as RecordingFile?) }
                    ForEach(m.recordings, id: \.url) { file in
                        Text(verbatim: file.relativePath).tag(Optional(file))
                    }
                }.frame(maxWidth: 380).disabled(m.recordings.isEmpty)
                Button { m.refresh() } label: { Label(lang["刷新"], systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r")
                    .help(lang["重新扫描记录目录及其子文件夹，重新读取当前 CSV（⌘R）"])
                Button(lang["导入表内记录…"]) { offline = true }
                    .sheet(isPresented: $offline) { OfflinePanel(m: m) }
                Text(lang.text("%@ 条记录", m.recordings.count)).foregroundStyle(Color.muted)
                Spacer()
                Group {
                    Button(lang["在访达中显示"]) {
                        if let file = m.selectedRecording { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                    }
                    Button(lang["导出 CSV…"]) { export() }
                    Divider().frame(height: 18)
                    Button { deletionTarget = m.selectedRecording } label: {
                        Label(lang["删除…"], systemImage: "trash").foregroundStyle(Color.signal)
                    }
                }.disabled(m.selectedRecording == nil)
            }.bar()
            .alert(lang["将这条记录移到废纸篓？"], isPresented: Binding(
                get: { deletionTarget != nil }, set: { if !$0 { deletionTarget = nil } }
            ), presenting: deletionTarget) { file in
                Button(lang["取消"], role: .cancel) {}
                Button(lang["移到废纸篓"], role: .destructive) { m.deleteRecording(file, language:lang) }
            } message: { file in
                Text(lang.text("「%@」\n文件会从记录目录移除，可在访达的废纸篓中恢复。", file.relativePath))
            }
            if let error = m.archiveError {
                Text(error.render(lang)).foregroundStyle(Color.signal).textSelection(.enabled)
            }
            if let file = m.selectedRecording {
                RecordingChart(url: file.url, revision: m.recordingRevision)
                    .id(file.url)
            } else {
                ContentUnavailableView(lang["还没有已完成的记录"], systemImage: "chart.xyaxis.line",
                    description: Text(lang["可在实时监测中开始记录，或将 CSV 放入记录目录后点「刷新」。"]))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(6)
        .onAppear { m.refresh() }
    }

    private func export() {
        guard let url = m.selectedRecording?.url else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = url.lastPathComponent
        guard panel.runModal() == .OK, let to = panel.url, to != url else { return }
        do { try Data(contentsOf:url,options:.mappedIfSafe).write(to:to,options:.atomic) }
        catch { m.error = error.localizedDescription }
    }
}

private struct RecordingChart: View {
    @Environment(\.appLanguage) private var lang
    let url: URL
    let revision: Int
    @State private var series: Series?
    @State private var selected: Channel?
    @State private var message = "读取中…"

    private struct Request: Hashable {
        let revision: Int
        let channel: Channel?
    }

    var body: some View {
        VStack(spacing: 6) {
            if let s = series, let c = s.channel {
                HStack {
                    Picker(lang["通道"], selection: Binding(get: { c }, set: { selected = $0 })) {
                        ForEach(s.channels) { Text(lang[$0.title]).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 490)
                    Spacer()
                    Text(lang.text("%@ 点   ·   %@", s.count, duration(s.duration))).foregroundStyle(Color.muted)
                }
                Scope(traces:[Trace(channel:c,points:s.points)],live:false,shown:.constant([c]))
                    .id(Request(revision: revision, channel: c))
                HStack {
                    if s.points.count < s.count { Text(lang["概览保留极值，游标及窗口统计基于概览点"]).foregroundStyle(Color.signal) }
                    Spacer()
                    Text(lang.text("全程最低  %@ %@", number(s.minimum,5), c.unit))
                    Text(lang.text("平均  %@ %@", number(s.mean,5), c.unit))
                    Text(lang.text("最高  %@ %@", number(s.maximum,5), c.unit))
                }.monospacedDigit().foregroundStyle(c.tint).panel(5)
            } else {
                Text(lang[message]).frame(maxWidth: .infinity,maxHeight: .infinity)
            }
        }
        .task(id: Request(revision: revision, channel: selected)) {
            let field = selected
            message = "读取中…"
            series = nil
            let job = Task.detached { [url] in
                try Series.read(url, channel: field, fallbackToFirstChannel: true)
            }
            do {
                let values = try await withTaskCancellationHandler(operation: { try await job.value },
                                                                  onCancel: { job.cancel() })
                if !Task.isCancelled { series = values }
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
