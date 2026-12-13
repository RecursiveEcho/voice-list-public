import SwiftUI
import WidgetKit
import os

private let log = Logger(subsystem:"local.suikouji.desktop.widget",category:"Timeline")

struct ListEntry: TimelineEntry {
    let date = Date()
    let state: WidgetState?
}

struct ListProvider: TimelineProvider {
    func placeholder(in context: Context) -> ListEntry {
        let items = ["整理本周的工作清单", "取快递", "准备明天的会议材料"]
        let rows = items.enumerated().map { i, title in
            WidgetState.Row(item: Todo(id:i, title:title, due:nil, done:0, urgent:0, updated:0),key:UUID())
        }
        return ListEntry(state: WidgetState(rows:rows,total:rows.count,status:"待办",connected:true,micKey:UUID()))
    }

    func getSnapshot(in context:Context,completion:@escaping(ListEntry)->Void) {
        completion(context.isPreview ? placeholder(in:context) : entry())
    }

    func getTimeline(in context:Context,completion:@escaping(Timeline<ListEntry>)->Void) {
        completion(Timeline(entries:[entry()], policy:.after(Date().addingTimeInterval(900))))
    }

    private func entry() -> ListEntry {
        do {
            let state = try WidgetState.load()
            log.notice("Snapshot loaded, rows \(state.rows.count,privacy:.public)")
            return ListEntry(state:state)
        } catch {
            log.error("Widget snapshot unavailable, code \((error as NSError).code,privacy:.public)")
            return ListEntry(state:nil)
        }
    }
}

struct ListWidgetView: View {
    let entry: ListEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    private var large: Bool { family == .systemLarge }
    private var accent:Color { scheme == .dark ? Color(red:0.55,green:0.7,blue:1) : Color(red:0.15,green:0.3,blue:0.8) }
    private var recordURL:URL {
        guard let state=entry.state,state.connected else {return WidgetState.list}
        return state.micLink
    }
    var body: some View {
        let state=entry.state
        let limit = large ? 6 : 2
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:7) {
                Link(destination:WidgetState.list) {
                    HStack(spacing:6) {
                        Image(systemName:"waveform").widgetAccentable()
                        Text("随口记").fontWeight(.bold)
                        if let state { Text("\(state.total)").fontWeight(.medium) }
                    }.font(.system(size:large ? 17:15)).foregroundStyle(accent)
                }
                Spacer()
                Link(destination:WidgetState.android) {
                    Image(systemName:"qrcode").font(.system(size:16)).frame(width:26,height:26)
                }.accessibilityLabel("安装安卓")
                Link(destination:recordURL) {
                    Label("说一段",systemImage:"mic.fill")
                        .font(.system(size:13,weight:.semibold)).foregroundStyle(accent)
                        .padding(.horizontal,11).frame(height:29)
                        .background(accent.opacity(0.09),in:Capsule())
                        .overlay(Capsule().strokeBorder(accent.opacity(0.32)))
                }
            }
            Divider().padding(.top,large ? 11:6)
            if let state, !state.rows.isEmpty {
                ForEach(Array(state.rows.prefix(limit))) { row in
                    HStack(spacing:6) {
                        Link(destination:state.connected ? row.link : WidgetState.list) {
                            Image(systemName:"circle")
                                .font(.system(size:18)).foregroundStyle(row.item.urgent == 1 ? Color.orange : accent)
                                .frame(width:25,height:32).contentShape(Rectangle())
                        }.accessibilityLabel("完成 "+row.item.title)
                        Text(row.item.title).font(.system(size:14,weight:.medium))
                            .lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).privacySensitive()
                        if row.item.due != nil {
                            Text(row.item.timeLabel).font(.system(size:12)).monospacedDigit()
                                .foregroundStyle(.secondary).fixedSize()
                        }
                    }.frame(maxHeight:large ? 38:33)
                    if row.id != state.rows.prefix(limit).last?.id { Divider().padding(.leading,31) }
                }
                Spacer(minLength:0)
            } else {
                Spacer(minLength:0)
                HStack {
                    Spacer()
                    VStack(spacing:large ? 10:4) {
                        if large {
                            Image(systemName:state?.connected == true ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                                .font(.system(size:32,weight:.medium)).foregroundStyle(accent)
                        }
                        Text(state?.status == "已同步" ? "暂无待办" : state?.status ?? "打开随口记连接清单")
                            .font(.system(size:large ? 17:14,weight:.semibold))
                        if state?.connected == true {
                            Text("点「说一段」，一次记下几件事").font(.system(size:12)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                Spacer(minLength:0)
            }
            HStack(spacing:5) {
                Circle().fill(state?.connected == true ? Color.green : .orange).frame(width:6,height:6)
                Text(state?.status ?? "等待同步")
                Spacer()
                if let state, state.total>limit { Text("还有 \(state.total-limit) 条") }
                Text("全部待办")
                Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
            }.foregroundStyle(.secondary).font(.system(size:12)).padding(.top,4)
        }
        .widgetURL(WidgetState.list)
        .containerBackground(.background, for:.widget)
    }
}

struct VoiceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind:WidgetState.kind,provider:ListProvider()) {entry in ListWidgetView(entry:entry)}
            .configurationDisplayName("随口记")
            .description("查看和勾选待办，点「说一段」录音。")
            .supportedFamilies([.systemMedium,.systemLarge])
    }
}

@main struct VoiceWidgets: WidgetBundle {
    var body: some Widget { VoiceWidget() }
}
