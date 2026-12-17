import AppKit
import Foundation

/// ~/.config/release-panel/config.json: {"url": "http://127.0.0.1:8791", "token": "..."}
struct PanelConfig: Decodable {
    var url: String
    var token: String

    static let path = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/release-panel/config.json")

    static func load() -> PanelConfig? {
        guard let data = try? Data(contentsOf: path) else { return nil }
        return try? JSONDecoder().decode(PanelConfig.self, from: data)
    }
}

/// Talks to the release-agent server: an SSE stream for state, POSTs for actions.
@MainActor
final class Client: ObservableObject {
    @Published var state: AppState?
    @Published var connected = false
    @Published var configMissing = false
    @Published var toast: String?
    private var toastIsNetwork = false   // a "can't reach the server" toast clears itself once the stream is back
    /// Identifiers of tasks the user already saw; a new one drops the paper.
    var onNewActiveTask: (() -> Void)?
    /// Images that were missing and now exist
    var onImagesReady: (([ReadyImage]) -> Void)?
    private var imageStatus: [String: String] = [:]   // "ident/app/tag" -> ok | missing | unknown | pending

    private var config: PanelConfig?
    private var seenActive = Set<String>()
    private var streamTask: Task<Void, Never>?

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func start() {
        config = PanelConfig.load()
        configMissing = config == nil
        streamTask?.cancel()
        guard config != nil else { return }
        streamTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.stream()
                self?.connected = false
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) -> URLRequest? {
        guard let c = config, let url = URL(string: c.url + path) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    private func stream() async {
        guard var req = request("/api/events") else { return }
        req.timeoutInterval = 60  // server sends a keepalive every 15s
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                toast = "服务端返回 \((resp as? HTTPURLResponse)?.statusCode ?? 0)，检查 token"
                return
            }
            connected = true
            if toastIsNetwork { toast = nil; toastIsNetwork = false }
            for try await line in bytes.lines {
                guard line.hasPrefix("data: ") else { continue }
                let json = Data(line.dropFirst(6).utf8)
                do {
                    apply(try decoder.decode(AppState.self, from: json))
                } catch {
                    toast = "状态解析失败：\(error)"
                }
            }
        } catch {
            if !Task.isCancelled { connected = false }
        }
    }

    private func apply(_ s: AppState) {
        let active = Set(s.tasks.filter { $0.visible && $0.status == "active" }.map(\.identifier))
        let fresh = active.subtracting(seenActive)
        seenActive.formUnion(active)
        // only missing -> ok counts (not pending -> ok right after a restart)
        var ready: [ReadyImage] = [], now: [String: String] = [:]
        for t in s.tasks where t.visible && t.status == "active" {
            for i in t.items where ["planned", "pushed"].contains(i.state) {
                guard let st = i.image?.status else { continue }
                let key = "\(t.identifier)/\(i.app)/\(i.tag)"
                now[key] = st
                if st == "ok" && imageStatus[key] == "missing" { ready.append(ReadyImage(app: i.app, tag: i.tag, issue: t.identifier, url: t.url)) }
            }
        }
        imageStatus = now
        state = s
        if !fresh.isEmpty { onNewActiveTask?() }
        if !ready.isEmpty { onImagesReady?(ready) }
    }

    // MARK: actions

    @discardableResult
    private func post(_ path: String, _ body: [String: Any] = [:]) async -> (Int, [String: Any]) {
        guard let req = request(path, method: "POST", body: body) else { return (0, [:]) }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if code >= 300 { toast = (obj["error"] as? String) ?? "HTTP \(code)"; toastIsNetwork = false }
            return (code, obj)
        } catch {
            // usually the ssh tunnel dropped (Mac slept, network changed); launchd restarts it within seconds
            toast = "连不上服务端（ssh 隧道断了？几秒后自动重连）：\(error.localizedDescription)"
            toastIsNetwork = true
            let shown = toast
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                if let self, self.toastIsNetwork, self.toast == shown, self.connected { self.toast = nil; self.toastIsNetwork = false }
            }
            return (0, [:])
        }
    }

    /// Push all of the release's Git edits, or only `only` (some apps ahead of the others).
    func push(_ t: RTask, only: [Item]? = nil) async {
        let planned = t.items.filter { $0.state == "planned" }
        if let only, only.count < planned.count {
            var apps: [String: String] = [:]
            for i in only { if let id = i.planId { apps[i.app] = id } }
            guard !apps.isEmpty else { return }
            await post("/api/tasks/\(t.identifier)/push", ["apps": apps])
        } else {
            guard let id = t.plan.id else { return }
            await post("/api/tasks/\(t.identifier)/push", ["plan_id": id])
        }
    }

    func diff(_ t: RTask, _ i: Item) async {
        await post("/api/tasks/\(t.identifier)/apps/\(i.app)/diff")
    }

    func sync(_ t: RTask, _ i: Item) async {
        guard let d = i.diff?.diff.id else { return }
        await post("/api/tasks/\(t.identifier)/apps/\(i.app)/sync", ["diff_id": d])
    }

    func dismiss(_ t: RTask) async { await post("/api/tasks/\(t.identifier)/dismiss") }

    func override(_ t: RTask, _ releases: [(String, String)]?) async {
        var body: [String: Any] = ["releases": NSNull()]  // null clears the override
        if let releases {
            body["releases"] = releases.map { ["app": $0.0, "tag": $0.1] }
        }
        await post("/api/tasks/\(t.identifier)/override", body)
    }

    func reextract(_ t: RTask) async { await post("/api/tasks/\(t.identifier)/reextract") }

    func poll() async { await post("/api/poll") }
}
