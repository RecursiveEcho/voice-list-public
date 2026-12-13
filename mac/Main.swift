import SwiftUI
import WebKit
import AppKit

final class CardHost: NSHostingView<Card> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class DesktopPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@main @MainActor final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, WKNavigationDelegate, WKUIDelegate {
    let store = Store()
    private var panel: DesktopPanel!
    private var window: NSWindow?
    private var pairWindow:NSWindow?
    private var pairing:Pairing?
    private var status: NSStatusItem!
    private var showMenu: NSMenuItem!
    private var devicesItem: NSMenuItem!
    private var web: WKWebView?
    var ready = false
    var launchURL:URL?
    var recordingPanel:NSPanel?

    static func main() {
        let app=NSApplication.shared
        let delegate=App()
        app.setActivationPolicy(.accessory)
        app.delegate=delegate
        withExtendedLifetime(delegate) {app.run()}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        installCard()
        Task {
            await store.start()
            ready=true
            if let url=launchURL {
                launchURL=nil
                handle(url)
            } else if !CommandLine.arguments.contains("--desktop") { openList() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refresh),name:NSWorkspace.didWakeNotification,object:nil)
    }

    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        if ready { openList() }
        return true
    }

    func installMenu() {
        status=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        status.button?.image=NSImage(systemSymbolName:"waveform",accessibilityDescription:"随口记")
        status.button?.toolTip="随口记"
        let menu=NSMenu()
        func add(_ name:String,_ action:Selector)->NSMenuItem {
            let item=NSMenuItem(title:name,action:action,keyEquivalent:"")
            item.target=self
            menu.addItem(item)
            return item
        }
        _=add("打开随口记",#selector(openList))
        devicesItem=add("设备与配对",#selector(installPhone))
        menu.delegate=self
        _=add("刷新清单",#selector(refresh))
        menu.addItem(.separator())
        showMenu=add("隐藏备用桌面卡片",#selector(toggleCard))
        _=add("重置备用卡片位置",#selector(resetCard))
        menu.addItem(.separator())
        _=add("退出随口记",#selector(stop))
        status.menu=menu
        let edit=NSMenu(title:"编辑")
        for (name,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        let menuBar=NSMenu()
        menuBar.addItem(NSMenuItem())
        menuBar.items.first?.submenu=NSMenu(title:"随口记")
        menuBar.addItem(NSMenuItem())
        menuBar.items.last?.submenu=edit
        NSApp.mainMenu=menuBar
    }

    func installCard() {
        let view=Card(store:store, open:{ [weak self] in self?.openList() },android:{ [weak self] in self?.installPhone() })
        panel=DesktopPanel(contentRect:NSRect(x:0,y:0,width:344,height:344),
                           styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title="随口记 · 桌面清单"
        panel.isOpaque=false
        panel.backgroundColor = .clear
        panel.hasShadow=true
        panel.hidesOnDeactivate=false
        panel.isMovableByWindowBackground=true
        panel.isReleasedWhenClosed=false
        panel.level=NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopIconWindow))+2)
        panel.collectionBehavior=[.canJoinAllSpaces,.stationary,.ignoresCycle,.fullScreenNone]
        panel.contentView=CardHost(rootView:view)
        if !panel.setFrameUsingName("VoiceListCard") { positionCard() }
        panel.setFrameAutosaveName("VoiceListCard")
        UserDefaults.standard.register(defaults:["hideCard":true])
        if UserDefaults.standard.bool(forKey:"hideCard") {
            showMenu.title="显示备用桌面卡片"
        } else { panel.orderFrontRegardless() }
    }

    private func positionCard() {
        guard let area=NSScreen.screens.first?.visibleFrame else {return}
        panel.setFrameTopLeftPoint(NSPoint(x:min(area.minX+556,area.maxX-352),y:area.maxY-15))
    }

    @objc func toggleCard() {
        if panel.isVisible {
            panel.orderOut(nil)
            UserDefaults.standard.set(true,forKey:"hideCard")
            showMenu.title="显示备用桌面卡片"
        } else {
            panel.orderFrontRegardless()
            UserDefaults.standard.set(false,forKey:"hideCard")
            showMenu.title="隐藏备用桌面卡片"
        }
    }
    @objc func resetCard() {
        positionCard()
        if !panel.isVisible {toggleCard()}
    }
    @objc func refresh() {Task {await store.refresh()}}
    @objc func stop() {
        Task {
            await store.stopMic(save:false)
            NSApp.terminate(nil)
        }
    }

    private func show(_ target:NSWindow) {
        NSApp.activate(ignoringOtherApps:true)
        target.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === pairWindow {
            pairing?.stop()
            pairing=nil
            pairWindow=nil
        }
    }

    func menuWillOpen(_ menu:NSMenu) {
        if let phone=store.devices["android"] {
            devicesItem.title = "已配对 · " + (phone.isEmpty ? "安卓手机" : phone)
        } else {
            devicesItem.title = "设备与配对 · 安装安卓"
        }
    }

    @objc func installPhone() {
        if !store.connected {openList();return}
        if let win=pairWindow,win.isVisible {show(win);return}
        let pair=Pairing(store:store)
        let host=NSHostingController(rootView:PairView(pair:pair,store:store,close:{ [weak self] in self?.pairWindow?.close() }))
        let win=NSWindow(contentViewController:host)
        win.delegate=self
        pairing=pair
        Task { await store.refresh() }
        win.title="随口记 · 设备与配对"
        win.styleMask=[.titled,.closable]
        win.isReleasedWhenClosed=false
        win.center()
        pairWindow=win
        show(win)
    }

    @objc func openList() {
        if let win=window {
            if web?.url==nil {web?.load(URLRequest(url:service))}
            show(win)
            return
        }
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:730,height:790),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        w.title="随口记"
        w.isReleasedWhenClosed=false
        w.minSize=NSSize(width:400,height:470)
        w.center()
        w.setFrameAutosaveName("VoiceListWindow")
        let page=WKWebView()
        page.navigationDelegate=self
        page.uiDelegate=self
        w.contentView=page
        page.load(URLRequest(url:service))
        window=w
        web=page
        show(w)
    }

    func webView(_ webView:WKWebView, decidePolicyFor navigationAction:WKNavigationAction,
                 decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        let url=navigationAction.request.url
        decisionHandler(url?.absoluteString.hasPrefix(service.absoluteString)==true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame:WKFrameInfo, type:WKMediaCaptureType,
                 decisionHandler:@escaping (WKPermissionDecision)->Void) {
        let allowed = origin.protocol=="https" && origin.host==service.host && frame.isMainFrame && type == .microphone
        decisionHandler(allowed ? .grant : .deny)
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let w=window,w.isVisible {
            let alert=NSAlert()
            alert.messageText="未连上随口记"
            alert.informativeText="请检查网络后重试"
            alert.addButton(withTitle:"重试")
            alert.addButton(withTitle:"取消")
            alert.beginSheetModal(for:w){ response in
                if response == .alertFirstButtonReturn { webView.load(URLRequest(url:service)) }
            }
        }
    }
}
