import AppKit
import SwiftUI

let voiceBlue = Color(red:0.15,green:0.3,blue:0.8)

struct MoveArea: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event:NSEvent) { window?.performDrag(with:event) }
    }
    func makeNSView(context:Context) -> Handle {Handle()}
    func updateNSView(_ nsView:Handle,context:Context) {}
}

struct Card: View {
    @ObservedObject var store: Store
    let open: () -> Void
    let android: () -> Void
    @Environment(\.colorScheme) var scheme
    private var accent: Color { scheme == .dark ? Color(red:0.55,green:0.7,blue:1) : voiceBlue }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:9) {
                Button(action:open){
                    HStack(spacing:8) {
                        Image(systemName:"waveform").font(.system(size:16,weight:.semibold))
                            .frame(width:28,height:28).foregroundStyle(.white).background(voiceBlue,in:RoundedRectangle(cornerRadius:8))
                        Text("随口记").font(.system(size:17,weight:.semibold))
                        if !store.tasks.isEmpty { Text("\(store.tasks.count)").font(.system(size:14,weight:.medium)).foregroundStyle(accent) }
                    }
                }.help("打开完整清单")
                MoveArea().frame(maxWidth:.infinity).frame(height:32).help("拖动桌面组件")
                Button(action:android) {
                    Image(systemName:"qrcode").font(.system(size:16,weight:.medium)).frame(width:26,height:30).contentShape(Rectangle())
                }.help("设备与配对").accessibilityLabel("设备与配对")
                Button(action:open) {
                    Image(systemName:"arrow.up.right.square").font(.system(size:16,weight:.medium)).frame(width:24,height:30).contentShape(Rectangle())
                }.help("打开清单").accessibilityLabel("打开清单")
            }.buttonStyle(.plain).padding(.bottom,9)
            Divider()
            if store.tasks.isEmpty {
                Spacer()
                Button(action:open) {
                    VStack(spacing:10) {
                        Image(systemName:store.working ? "waveform" : store.connected ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                            .font(.system(size:32,weight:.medium)).foregroundStyle(accent)
                        Text(store.working ? "正在整理待办" : store.connected ? (store.state=="有原文待整理" ? "查看未整理的原文" : "暂无待办") : store.state)
                            .font(.system(size:16,weight:.semibold))
                        Text(store.connected ? "点下方话筒，一次说几件事" : "点此打开清单").font(.system(size:13)).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity)
                }.buttonStyle(.plain)
                Spacer()
            } else {
                ScrollView(.vertical,showsIndicators:false) {
                    LazyVStack(spacing:0){
                        ForEach(store.tasks){ item in
                            HStack(spacing:6) {
                                Button { Task { await store.complete(item) } } label: {
                                    Image(systemName:store.pendingID==item.id ? "ellipsis.circle" : "circle")
                                        .font(.system(size:18,weight:.regular))
                                        .foregroundStyle(item.urgent != 0 ? .orange : accent)
                                        .frame(width:28,height:36).contentShape(Rectangle())
                                }.help("勾选完成").accessibilityLabel("完成 "+item.title)
                                    .disabled(store.pendingID != nil || !store.connected)
                                Button(action:open) {
                                    HStack(spacing:7) {
                                        Text(item.title).font(.system(size:14,weight:.medium)).lineLimit(1)
                                            .frame(maxWidth:.infinity,alignment:.leading)
                                        if item.due != nil {
                                            Text(item.timeLabel).font(.system(size:12,weight:.medium)).monospacedDigit()
                                                .foregroundStyle(.secondary).fixedSize()
                                        }
                                    }.frame(height:40).contentShape(Rectangle())
                                }
                            }.buttonStyle(.plain)
                            if item.id != store.tasks.last?.id { Divider().padding(.leading,34) }
                        }
                    }
                }.padding(.vertical,3)
            }
            Divider()
            HStack(spacing:6) {
                if store.recording {
                    Button("取消"){Task{ await store.stopMic(save:false) }}.buttonStyle(.plain)
                    Text(String(format:"%d:%02d",store.seconds/60,store.seconds%60)).foregroundStyle(.red).monospacedDigit()
                } else {
                    Button(action:open) {
                        HStack(spacing:6) {
                            Circle().fill(store.connected ? Color.green : .orange).frame(width:6,height:6)
                            Text(store.message.isEmpty ? store.state : store.message)
                                .font(.system(size:12)).lineLimit(2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                    }.buttonStyle(.plain)
                }
                Spacer(minLength:0)
                Button { Task { await store.toggleMic() } } label:{
                    HStack(spacing:6) {
                        Image(systemName:store.recording ? "stop.fill" : (store.sending ? "waveform" : "mic.fill"))
                        Text(store.recording ? "说完了" : store.sending ? "整理中" : "说一段")
                    }.font(.system(size:14,weight:.semibold)).foregroundStyle(.white)
                        .frame(width:107,height:36)
                        .background(store.recording ? Color(red:0.78,green:0.2,blue:0.17) : voiceBlue,in:Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).disabled(store.sending || (!store.connected && !store.recording))
            }.padding(.top,11)
        }
        .padding(.horizontal,18).padding(.vertical,16)
        .frame(width:344,height:344)
        .background(Color(nsColor:.windowBackgroundColor).opacity(0.97))
        .clipShape(RoundedRectangle(cornerRadius:24,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:24,style:.continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

@MainActor final class Pairing: ObservableObject {
    let store:Store
    init(store:Store){ self.store=store }
    @Published var qr:NSImage?
    @Published var code=""
    @Published var problem=""
    @Published var generating=false
    @Published var paired=false
    @Published var inviting=false
    @Published var installer=false
    @Published var until=Date()
    private var monitor:Task<Void,Never>?

    func start() {
        monitor?.cancel()
        inviting=true
        generating=true
        qr=nil
        code=""
        problem=""
        paired=false
        monitor=Task {
            do {
                let pair=try await store.android()
                try Task.checkCancellation()
                let raw=String(pair.image.split(separator:",").last!)
                installer=pair.installer
                qr=Data(base64Encoded:raw).flatMap(NSImage.init(data:))
                code=String(pair.code.prefix(4))+" "+String(pair.code.suffix(4))
                until=Date().addingTimeInterval(300)
                generating=false
                while Date()<until {
                    try await Task.sleep(for:.seconds(2))
                    let status=try await store.pairStatus(pair.receipt)
                    try Task.checkCancellation()
                    if status=="paired" {
                        paired=true
                        inviting=false
                        qr=nil
                        code=""
                        await store.refresh()
                        return
                    }
                    if status=="expired" { break }
                }
                qr=nil
                code=""
                if !paired { problem="连接码已失效，请刷新" }
            } catch {
                if Task.isCancelled {return}
                generating=false
                problem=qr == nil ? error.localizedDescription : "连接状态暂时不可用，已登录的手机无需重连"
            }
        }
    }

    func stop() { monitor?.cancel();monitor=nil;qr=nil;code="" }
}

struct PairView: View {
    @ObservedObject var pair: Pairing
    @ObservedObject var store: Store
    let close:()->Void
    var hasPhone:Bool {store.devices["android"] != nil}
    func device(_ title:String, _ icon:String, _ model:String) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon).font(.title2).foregroundStyle(.blue).frame(width:30)
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(model.isEmpty ? "型号暂不可用" : model).font(.body.weight(.medium)).textSelection(.enabled)
            }
            Spacer()
        }.padding(.vertical,10)
    }
    var body: some View {
        VStack(spacing:12) {
            if !pair.inviting {
                if hasPhone || pair.paired {
                    Image(systemName:"checkmark.circle.fill").font(.system(size:40)).foregroundStyle(.green)
                    Text("配对成功").font(.title2.bold())
                    Text("已共用一份清单").foregroundStyle(.secondary)
                } else {
                    Image(systemName:"laptopcomputer.and.iphone").font(.system(size:36)).foregroundStyle(.blue)
                    Text("设备与配对").font(.title2.bold())
                    Text("已连接的手机打开随口记后会自动显示").foregroundStyle(.secondary)
                }
                VStack(spacing:0) {
                    device("这台电脑","laptopcomputer",store.devices["mac"] ?? "Mac")
                    if let name=store.devices["android"] {
                        Divider()
                        device("安卓手机","iphone",name)
                    }
                }.padding(.horizontal,14).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
                    .frame(width:312).padding(.vertical,8)
                Button(hasPhone ? "安装安卓或连接其他设备" : "安装安卓 · 生成连接码") {pair.start()}
                Button("完成",action:close).keyboardShortcut(.defaultAction)
            } else {
                Text(pair.installer ? "安装安卓端" : "连接设备").font(.title2.bold())
                Text(pair.installer ? "用手机浏览器扫码，下载并安装随口记" : "用自己的手机扫码，登录网页版随口记")
                if let qr=pair.qr {
                    Image(nsImage:qr).interpolation(.none).resizable().frame(width:196,height:196)
                    Text(pair.installer ? "首次打开输入连接码，升级无需重连" : "也可在另一台设备输入连接码").foregroundStyle(.secondary)
                    Text(pair.code).font(.system(size:28,weight:.bold,design:.rounded)).monospacedDigit()
                    if pair.problem.isEmpty {
                        TimelineView(.periodic(from:.now,by:1)){ context in
                            let remaining=Int(pair.until.timeIntervalSince(context.date))
                            Text(remaining>0 ? String(format:"连接码 %d:%02d 后失效",remaining/60,remaining%60) : "连接码已失效").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                } else if pair.generating { ProgressView().frame(height:180) }
                if !pair.problem.isEmpty {Text(pair.problem).foregroundStyle(.red).multilineTextAlignment(.center)}
                Button("刷新连接码") {pair.start()}.disabled(pair.generating)
            }
        }.frame(width:366,height:478)
    }
}
