import SwiftUI
import AppKit
import WidgetKit

extension App {
    func application(_ application:NSApplication, open urls:[URL]) {
        guard let url=urls.first, url.scheme=="suikouji" else {return}
        if !ready { launchURL=url; return }
        handle(url)
    }

    func handle(_ url:URL) {
        if url==WidgetState.list {openList();return}
        if url==WidgetState.android {installPhone();return}
        guard let snapshot=store.snapshot,store.connected else {refresh(); return}
        if url==snapshot.micLink {
            if store.recording || store.sending { showRecording();return }
            store.publishWidget(rotateMic:true)
            Task {
                await store.toggleMic()
                showRecording()
            }
        } else if let row=snapshot.rows.first(where:{$0.link==url}),store.tasks.contains(row.item) {
            Task { await store.complete(row.item) }
        } else {
            WidgetCenter.shared.reloadTimelines(ofKind:WidgetState.kind)
        }
    }

    func showRecording() {
        if recordingPanel==nil {
            let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:320,height:58),
                              styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.title="随口记录音"
            panel.isOpaque=false
            panel.backgroundColor = .clear
            panel.level = .floating
            panel.hidesOnDeactivate=false
            panel.isReleasedWhenClosed=false
            panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
            panel.contentView=NSHostingView(rootView:RecordingStrip(store:store){ [weak self] in self?.recordingPanel?.orderOut(nil) })
            recordingPanel=panel
        }
        if let area=NSScreen.main?.visibleFrame {
            recordingPanel?.setFrameTopLeftPoint(NSPoint(x:area.midX-160,y:area.maxY-12))
        }
        recordingPanel?.orderFrontRegardless()
    }
}

struct RecordingStrip:View {
    @ObservedObject var store:Store
    let dismiss:()->Void
    var body:some View {
        HStack(spacing:12) {
            if store.recording {
                Image(systemName:"mic.fill").foregroundStyle(.red)
                Text(String(format:"%d:%02d",store.seconds/60,store.seconds%60)).monospacedDigit()
                Spacer()
                Button("取消") { Task{ await store.stopMic(save:false); dismiss() } }.buttonStyle(.plain)
                Button("说完了") { Task{await store.stopMic(save:true)} }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else if store.sending {
                ProgressView().controlSize(.small)
                Text("正在整理待办…")
            } else {
                Text(store.message.isEmpty ? store.state : store.message).lineLimit(2)
                Spacer()
                Button(action:dismiss) {Image(systemName:"xmark")}.buttonStyle(.plain)
            }
        }
        .padding(.horizontal,17).frame(width:320,height:58)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:19))
        .onChange(of:store.message) { _,message in
            if message.isEmpty && !store.recording && !store.sending {dismiss()}
        }
    }
}
