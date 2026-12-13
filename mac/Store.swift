import AppKit
import WidgetKit
import AVFoundation
import WebKit
import SwiftUI
import IOKit

let service = URL(string: Bundle.main.object(forInfoDictionaryKey:"VoiceListURL") as! String)!

struct Feed: Decodable {
    struct Draft: Decodable { let working: Bool }
    let items: [Todo]
    let drafts: [Draft]
    let devices: [String:String]?
}
struct AndroidPair: Decodable {
    let installer: Bool
    let code: String
    let image: String
    let receipt: String
}
struct APIError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

@MainActor final class Store: NSObject, ObservableObject, WKHTTPCookieStoreObserver {
    @Published var tasks: [Todo] = []
    @Published var state = "正在同步"
    @Published var connected = false
    @Published var devices: [String:String] = [:]
    private static let macModel: String = {
        let node = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard node != 0 else { return "Mac" }
        defer { IOObjectRelease(node) }
        guard let data = IORegistryEntryCreateCFProperty(node, "product-name" as CFString,
                                                        kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
        else { return "Mac" }
        return String(decoding:data.prefix(while:{$0 != 0}),as:UTF8.self)
    }()
    @Published var message = ""
    @Published var recording = false
    @Published var seconds = 0
    @Published var sending = false
    @Published var working = false
    @Published var pendingID: Int?
    private(set) var snapshot = try? WidgetState.load()
    private var recorder: AVAudioRecorder?
    private var clock: Timer?
    private var polling: Timer?
    private var alertDelay: Task<Void,Never>?
    private var etag: String?
    private var order = 0
    private let session = URLSession(configuration: .ephemeral)
    private let cookies = WKWebsiteDataStore.default().httpCookieStore
    private var credential: HTTPCookie?

    func start() async {
        cookies.add(self)
        await readLogin()
        polling = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        polling?.tolerance = 0.6
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { await readLogin() }
    }
    private func readLogin() async {
        credential = await cookies.allCookies().first { $0.name=="voice_session" && $0.domain==service.host && $0.path=="/voice-list/" }
        etag = nil
        await refresh()
    }

    private func request(_ path: String, _ method: String = "GET", body: Data? = nil,
                         type: String = "application/json", receipt: String? = nil) async throws -> (Data, HTTPURLResponse) {
        guard let cookie = credential else { throw APIError(reason:"打开清单连接设备") }
        var req = URLRequest(url: URL(string: "api/" + path, relativeTo: service)!.absoluteURL)
        req.httpMethod = method
        req.httpShouldHandleCookies = false
        req.timeoutInterval = method == "POST" ? 100 : 12
        req.setValue("1", forHTTPHeaderField:"X-Voice-List")
        req.setValue(HTTPCookie.requestHeaderFields(with:[cookie])["Cookie"],forHTTPHeaderField:"Cookie")
        if let receipt {req.setValue(receipt,forHTTPHeaderField:"X-Voice-Receipt")}
        if path == "tasks" {
            req.setValue(Self.macModel.addingPercentEncoding(withAllowedCharacters:.alphanumerics),
                         forHTTPHeaderField:"X-Voice-Mac")
            if let etag { req.setValue(etag,forHTTPHeaderField:"If-None-Match") }
        }
        if let body {
            req.httpBody = body
            req.setValue(type,forHTTPHeaderField:"Content-Type")
        }
        let (data, response) = try await session.data(for:req)
        let http = response as! HTTPURLResponse
        if http.statusCode == 401 {
            credential = nil
            throw APIError(reason:"打开清单重新连接")
        }
        if http.statusCode != 200 && http.statusCode != 304 {
            let detail = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
            throw APIError(reason: detail?["error"] as? String ?? "服务暂不可用")
        }
        return (data,http)
    }

    func refresh() async {
        order += 1
        let current = order
        do {
            let (data,http) = try await request("tasks")
            guard current == order else { return }
            if http.statusCode != 304 {
                let feed = try JSONDecoder().decode(Feed.self,from:data)
                devices = feed.devices ?? [:]
                tasks = feed.items.filter { $0.done == 0 }.sorted {
                    if $0.urgent != $1.urgent { return $0.urgent > $1.urgent }
                    return ($0.due ?? "z") < ($1.due ?? "z")
                }
                working = feed.drafts.contains(where: { $0.working })
                state = feed.drafts.isEmpty ? "已同步" : (working ? "正在整理" : "有原文待整理")
                etag = http.value(forHTTPHeaderField:"ETag")
            }
            connected = true
        } catch {
            guard current == order else { return }
            connected = false
            etag = nil
            if credential == nil { tasks = []; devices = [:]; state = "请连接设备" }
            else { state = "同步中断" }
        }
        publishWidget()
    }

    // Each displayed action has its own opaque URL. Retain it only while that
    // item is unchanged so another row can still be tapped during a refresh.
    func publishWidget(rotateMic: Bool = false) {
        let rows = tasks.prefix(6).map { item in
            snapshot?.rows.first { $0.item == item } ?? WidgetState.Row(item:item,key:UUID())
        }
        let next = WidgetState(rows:rows, total:tasks.count, status:state, connected:connected,
                               micKey:rotateMic ? UUID() : snapshot?.micKey ?? UUID())
        guard next != snapshot else { return }
        do {
            let target = WidgetState.file
            try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),
                withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try JSONEncoder().encode(next).write(to:target,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
            snapshot = next
            WidgetCenter.shared.reloadTimelines(ofKind:WidgetState.kind)
        } catch { show("小组件更新失败") }
    }

    func show(_ text: String) {
        message = text
        alertDelay?.cancel()
        alertDelay = Task {
            try? await Task.sleep(for:.seconds(4))
            if !Task.isCancelled { message = "" }
        }
    }

    func complete(_ item: Todo) async {
        pendingID = item.id
        defer { pendingID = nil }
        do {
            let data = try JSONSerialization.data(withJSONObject:["done":true,"updated":item.updated] as [String:Any])
            _ = try await request("tasks/\(item.id)","PATCH",body:data)
            show("已完成，可在清单恢复")
        } catch { show(error.localizedDescription) }
        await refresh()
    }
    func android() async throws -> AndroidPair {
        let (data,_) = try await request("pair?install=android","POST")
        return try JSONDecoder().decode(AndroidPair.self, from:data)
    }

    func pairStatus(_ receipt:String) async throws -> String {
        struct Status:Decodable {let status:String}
        let (data,_)=try await request("pair-status",receipt:receipt)
        return try JSONDecoder().decode(Status.self,from:data).status
    }

    func toggleMic() async {
        if recording { await stopMic(save:true);return }
        guard !sending, connected else { return }
        guard await AVCaptureDevice.requestAccess(for:.audio) else {
            show("请在系统设置中允许麦克风")
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        do {
            let mic = try AVAudioRecorder(url:url,settings:[
                AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:16000,
                AVNumberOfChannelsKey:1, AVLinearPCMBitDepthKey:16
            ])
            guard mic.record() else { throw APIError(reason:"未能开始录音") }
            recorder=mic
            seconds=0
            recording=true
            clock=Timer.scheduledTimer(withTimeInterval:1, repeats:true){ [weak self] _ in
                Task { @MainActor in
                    guard let self else {return}
                    self.seconds += 1
                    if self.seconds>=90 { await self.stopMic(save:true) }
                }
            }
        } catch { show(error.localizedDescription); try? FileManager.default.removeItem(at:url) }
    }

    func stopMic(save: Bool) async {
        guard let mic=recorder else {return}
        clock?.invalidate()
        mic.stop()
        recorder=nil
        recording=false
        let audio=save ? try? Data(contentsOf:mic.url) : nil
        mic.deleteRecording()
        if save {
            guard let audio else {show("录音读取失败，请重录");return}
            await send(audio)
        }
    }

    func send(_ audio: Data) async {
        sending=true
        defer {sending=false}
        do {
            let (data,_) = try await request("capture/"+UUID().uuidString.lowercased(),"POST",body:audio,type:"audio/wav")
            let result = try JSONDecoder().decode([String:Int].self,from:data)
            show("已记下 \(result["count"] ?? 0) 件事")
        } catch { show(error.localizedDescription) }
        await refresh()
    }
}
