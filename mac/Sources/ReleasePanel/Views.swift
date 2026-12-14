import AppKit
import SwiftUI

// MARK: - palette

enum Palette {
    static let paper = Color(red: 0.985, green: 0.972, blue: 0.94)
    static let card = Color.white
    static let ink = Color(red: 0.13, green: 0.13, blue: 0.15)
    static let faint = Color(red: 0.45, green: 0.45, blue: 0.48)
    static let green = Color(red: 0.12, green: 0.55, blue: 0.27)
    static let red = Color(red: 0.78, green: 0.16, blue: 0.16)
    static let orange = Color(red: 0.85, green: 0.47, blue: 0.05)
    static let blue = Color(red: 0.16, green: 0.38, blue: 0.82)
}

// MARK: - root

struct RootView: View {
    @ObservedObject var client: Client
    @ObservedObject var ctrl: PanelController

    var body: some View {
        // Step 1 (headOpen): the closed head grows from where it sits on the edge and cross-fades into the open
        // cat's head (the open cat starts out scaled down with its jaw shut). Step 2 (jawOpen): MouthView drops the jaw.
        let head = ctrl.headOpen
        let grow = Geo.mouthWidth / Geo.closed.width
        ZStack(alignment: .top) {
            if ctrl.expanded {
                MouthView(client: client, ctrl: ctrl)
                    .scaleEffect(head ? 1 : 1 / grow, anchor: .top)
                    .offset(head ? .zero : ctrl.tabOffset)
                    .opacity(head ? 1 : 0)
            }
            CatTab(client: client, ctrl: ctrl)
                .frame(width: Geo.closed.width, height: Geo.closed.height)
                .scaleEffect(head ? grow : 1, anchor: .top)
                .offset(head ? .zero : ctrl.tabOffset)
                .opacity(head ? 0 : 1)
                .allowsHitTesting(!ctrl.expanded)
            if let lines = ctrl.bubble, !ctrl.expanded {
                CatBubble(lines: lines, tailX: ctrl.tabOffset.width, below: ctrl.bubbleBelow,
                          onTap: { ctrl.expand() }, onClose: { ctrl.hideBubble() })
                    .scaleEffect(ctrl.bubbleShown ? 1 : 0.2, anchor: ctrl.bubbleBelow ? .top : .bottom)
                    .opacity(ctrl.bubbleShown ? 1 : 0)
                    .offset(y: ctrl.bubbleBelow ? Geo.closed.height - 2 : 0)
            }
            if ctrl.expanded {
                // the open head's click/drag area, never scaled, so the second click of a double click lands on it
                // even while the head is still growing
                Color.clear
                    .frame(width: Geo.mouthWidth, height: Geo.headHeight - 8)
                    .modifier(CatControls(client: client, ctrl: ctrl))
                    .help("单击闭嘴 · 双击保持张嘴 · 拖到任意位置")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .light)
    }
}

/// Click the head to open/close the mouth, drag it left/right, right-click for the menu.
struct CatControls: ViewModifier {
    @ObservedObject var client: Client
    @ObservedObject var ctrl: PanelController

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { ctrl.headClicked() }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in ctrl.dragChanged() }
                .onEnded { _ in ctrl.dragEnded() })
            .contextMenu {
                Button("刷新") { Task { await client.poll() } }
                Button("换成\(ctrl.catTheme.next.name)") { ctrl.switchTheme() }
                Button("重新加载配置") { client.start() }
                Button("打开配置文件") { NSWorkspace.shared.open(PanelConfig.path.deletingLastPathComponent()) }
                Divider()
                Button("退出") { NSApp.terminate(nil) }
            }
    }
}

// MARK: - the head glued to the top edge

struct CatTab: View {
    @ObservedObject var client: Client
    @ObservedObject var ctrl: PanelController
    @State private var bounce = false

    private func hop() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.4)) { bounce = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation { bounce = false } }
    }

    private var active: [RTask] { client.state?.tasks.filter { $0.visible && $0.status == "active" } ?? [] }
    private var syncing: Bool { active.contains { t in t.items.contains { $0.state == "syncing" } } }
    private var hasErrors: Bool { !(client.state?.errors ?? [:]).isEmpty }

    /// Badge on the closed head: red ! = error / not configured, blue = syncing, orange = releases waiting.
    private var badge: (Color, String)? {
        if client.configMissing { return (Palette.red, "!") }
        if !client.connected { return nil }
        if hasErrors { return (Palette.red, "!") }
        if syncing { return (Palette.blue, "↻") }
        if !active.isEmpty { return (Palette.orange, "\(active.count)") }
        return nil
    }

    private var hint: String {
        if client.configMissing { return "未配置：~/.config/release-panel/config.json" }
        if !client.connected { return "睡着了：连不上服务端（检查 ssh 隧道）" }
        if hasErrors { return "服务端有异常，点开看看" }
        if syncing { return "同步中" }
        if !active.isEmpty { return "\(active.count) 个发版任务：单击张嘴，双击张嘴并保持" }
        return "没有发版任务 · 单击张嘴（鼠标移开就闭上）· 双击保持张嘴 · 拖到任意位置 · 右键菜单"
    }

    var body: some View {
        ClosedCatArt(theme: ctrl.catTheme, asleep: client.configMissing || !client.connected)
            .overlay(alignment: .topTrailing) {
                if let b = badge {
                    Text(b.1)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .frame(minWidth: 16, minHeight: 16)
                        .padding(.horizontal, b.1.count > 1 ? 3 : 0)
                        .background(Capsule().fill(b.0))
                        .overlay(Capsule().stroke(Color.white, lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
            }
            .scaleEffect(bounce ? 1.1 : 1, anchor: .top)
            .modifier(CatControls(client: client, ctrl: ctrl))
            .onChange(of: active.count) { n in if n > 0 { hop() } }
            .onChange(of: ctrl.bubbleShown) { shown in if shown { hop() } }
            .help(hint)
    }
}

// MARK: - inside the mouth

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct MouthView: View {
    @ObservedObject var client: Client
    @ObservedObject var ctrl: PanelController
    @State private var contentHeight: CGFloat = 120

    private var tasks: [RTask] { client.state?.tasks.filter(\.visible) ?? [] }
    private var hidden: Int { (client.state?.tasks.count ?? 0) - tasks.count }

    var body: some View {
        let scrollH = max(40, min(contentHeight, ctrl.maxPaperHeight - Geo.openChrome))
        let mouthH = max(Geo.minMouth, scrollH + Geo.openChrome)
        let jaw: CGFloat = ctrl.jawOpen ? 1 : 0
        ZStack(alignment: .top) {
            OpenCatArt(theme: ctrl.catTheme, height: mouthH, jaw: jaw)
            VStack(alignment: .leading, spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let t = client.toast { toast(t) }
                        ForEach(Array((client.state?.errors ?? [:]).sorted(by: { $0.key < $1.key })), id: \.key) { e in
                            Text("[\(e.key)] \(e.value)")
                                .font(.system(size: 11)).foregroundColor(Palette.red).textSelection(.enabled)
                                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                        }
                        if tasks.isEmpty {
                            VStack(spacing: 4) {
                                Text("喵～肚子空空，没有待发的版本").foregroundColor(.white)
                                if hidden > 0 {
                                    Text("\(hidden) 张 issue 已上线 / 过时 / 非发版，已隐藏")
                                        .font(.caption).foregroundColor(.white.opacity(0.75))
                                }
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 18)
                        }
                        ForEach(Array(tasks.enumerated()), id: \.element.id) { e in
                            TaskCard(client: client, task: e.element, primary: e.offset == 0)
                        }
                    }
                    .padding(.vertical, 4)
                    .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
                }
                .frame(height: scrollH)
            }
            // fills the mouth; uncovered from the top as the jaw drops
            .modifier(JawReveal(theme: ctrl.catTheme, mouth: mouthH, p: jaw))
            .padding(.top, Geo.contentTop)
            .padding(.leading, Geo.contentLeading)
            .padding(.trailing, Geo.contentTrailing)
            CatFangs(theme: ctrl.catTheme, height: mouthH, jaw: jaw)
        }
        .frame(width: Geo.mouthWidth, height: mouthH, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .top)
        .foregroundColor(Palette.ink)
        .onPreferenceChange(HeightKey.self) { h in
            contentHeight = h
            let s = max(40, min(h, ctrl.maxPaperHeight - Geo.openChrome))
            ctrl.setContentHeight(max(Geo.minMouth, s + Geo.openChrome))
        }
        .onChange(of: ctrl.catTheme) { _ in   // another cat, another mouth size for the same list
            let s = max(40, min(contentHeight, ctrl.maxPaperHeight - Geo.openChrome))
            ctrl.setContentHeight(max(Geo.minMouth, s + Geo.openChrome))
        }
        .onExitCommand { ctrl.collapse() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("发版").font(.system(size: 14, weight: .bold)).foregroundColor(.white)
            if ctrl.pinned {
                Image(systemName: "pin.fill").font(.system(size: 10)).foregroundColor(.white.opacity(0.85))
                    .help("双击猫头张的嘴：鼠标移开也不闭嘴")
            }
            if let p = client.state?.polledAt {
                Text("同步于 \(ago(p))").font(.system(size: 11)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
            }
            Spacer()
            Button { ctrl.switchTheme() } label: {
                Image(systemName: "paintpalette").foregroundColor(.white)
            }
            .buttonStyle(.borderless).help("换成\(ctrl.catTheme.next.name)")
            Button { Task { await client.poll() } } label: {
                Image(systemName: "arrow.clockwise").foregroundColor(.white)
            }
            .buttonStyle(.borderless).help("立即拉取 Linear / Git / Argo")
            Button { ctrl.collapse() } label: {
                Image(systemName: "chevron.up").foregroundColor(.white)
            }
            .buttonStyle(.borderless).help("闭嘴 (Esc)")
        }
        .padding(.leading, Geo.headerLeading)
        .padding(.trailing, Geo.headerTrailing)
        .frame(height: Geo.headerHeight)
        .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
    }

    private func toast(_ t: String) -> some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Palette.orange)
            Text(t).font(.system(size: 12)).textSelection(.enabled)
            Spacer()
            Button { client.toast = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.orange, lineWidth: 1))
    }
}

func ago(_ ts: Double) -> String {
    let s = Int(Date().timeIntervalSince1970 - ts)
    if s < 60 { return "\(max(s, 0)) 秒前" }
    if s < 3600 { return "\(s / 60) 分钟前" }
    return "\(s / 3600) 小时前"
}

// MARK: - one Linear issue

struct TaskCard: View {
    @ObservedObject var client: Client
    let task: RTask
    let primary: Bool
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(task.identifier) { if let u = URL(string: task.url) { NSWorkspace.shared.open(u) } }
                    .buttonStyle(.link).font(.system(size: 12, weight: .semibold))
                if task.rollback { Chip(text: "回滚", color: Palette.red) }
                if task.isOverride { Chip(text: "手动", color: Palette.blue) }
                Spacer()
                Button { editing.toggle() } label: { Image(systemName: "pencil") }
                    .buttonStyle(.borderless).help("纠正要发的应用和 tag")
                Button { Task { await client.dismiss(task) } } label: { Image(systemName: "eye.slash") }
                    .buttonStyle(.borderless).help("隐藏这张 issue")
            }
            Text(task.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)

            extractionInfo

            if task.status == "needs_input" || editing {
                OverrideForm(client: client, task: task, apps: client.state?.apps ?? []) { editing = false }
            }

            ForEach(task.items) { ItemRow(item: $0) }

            if !task.plan.edits.isEmpty || task.busy != nil {
                GitSection(client: client, task: task, primary: primary)
            }
            if let e = task.plan.error { Text(e).font(.system(size: 11)).foregroundColor(Palette.red) }
            if let e = task.error { Text(e).font(.system(size: 11)).foregroundColor(Palette.red).textSelection(.enabled) }

            ForEach(task.items.filter { ["pushed", "syncing", "done"].contains($0.state) && ($0.state != "done" || $0.sync != nil) }) { i in
                ArgoSection(client: client, task: task, item: i)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.black.opacity(0.08)))
    }

    @ViewBuilder private var extractionInfo: some View {
        let ex = task.extraction
        if ex.model == nil {
            Label("AI 不可用，按标题规则提取，请核对", systemImage: "exclamationmark.triangle")
                .font(.system(size: 11)).foregroundColor(Palette.orange)
        }
        if let n = ex.notes, !n.isEmpty {
            Text(n).font(.system(size: 11)).padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.yellow.opacity(0.18)))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        ForEach((ex.problems ?? []).filter { !$0.hasPrefix("AI 不可用") }, id: \.self) {
            Text("⚠︎ \($0)").font(.system(size: 11)).foregroundColor(Palette.orange)
        }
        if let ign = ex.ignored, !ign.isEmpty {
            Text("不归本工具：\(ign.joined(separator: "、"))").font(.system(size: 11)).foregroundColor(Palette.faint)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundColor(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

struct ItemRow: View {
    let item: Item

    /// Before the push the change is git → new; after it, what runs → new.
    private var from: String {
        item.state == "planned" ? (item.gitTag ?? "?") : (item.liveTags.isEmpty ? "?" : item.liveTags.joined(separator: ","))
    }

    private var badge: (String, Color) {
        switch item.state {
        case "planned": return ("待推送", Palette.orange)
        case "pushed": return ("待同步", Palette.blue)
        case "syncing": return ("同步中", Palette.blue)
        case "done": return ("已上线", Palette.green)
        case "older": return ("比线上旧", .gray)
        default: return (item.state, .gray)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Chip(text: badge.0, color: badge.1)
                Text(item.app).font(.system(size: 12, design: .monospaced))
                Spacer()
                Text(from).font(.system(size: 12, design: .monospaced)).foregroundColor(Palette.faint)
                Image(systemName: "arrow.right").font(.system(size: 9)).foregroundColor(Palette.faint)
                Text(item.tag).font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundColor(Palette.green)
            }
            if let img = item.image { ImageLine(check: img, tag: item.tag) }
            HStack(spacing: 6) {
                Text("线上 \(item.liveTags.isEmpty ? "-" : item.liveTags.joined(separator: ","))")
                if item.evidenceOk == false {
                    Text("依据未在原文找到").foregroundColor(Palette.orange)
                }
                Text(item.evidence ?? "").lineLimit(1).truncationMode(.tail).help(item.evidence ?? "")
            }
            .font(.system(size: 10)).foregroundColor(Palette.faint)
        }
    }
}

// MARK: - ① git

struct GitSection: View {
    @ObservedObject var client: Client
    let task: RTask
    let primary: Bool
    @State private var skipped: Set<String> = []   // apps the user unticked; missing images are never ticked

    private var planned: [Item] { task.items.filter { $0.state == "planned" } }
    private func chosen(_ i: Item) -> Bool { !i.imageMissing && !skipped.contains(i.app) && i.planId != nil }
    private var selected: [Item] { planned.filter(chosen) }

    var body: some View {
        let multi = planned.count > 1
        VStack(alignment: .leading, spacing: 6) {
            Text(multi ? "① Git 改动（可以只推其中几个）" : "① Git 改动")
                .font(.system(size: 11, weight: .bold)).foregroundColor(Palette.faint)
            ForEach(planned) { i in
                let edits = task.plan.edits.filter { $0.app == i.app }
                VStack(alignment: .leading, spacing: 3) {
                    if multi {
                        HStack(spacing: 6) {
                            Toggle(isOn: Binding(get: { chosen(i) },
                                                 set: { on in if on { skipped.remove(i.app) } else { skipped.insert(i.app) } })) {
                                Text(i.app).font(.system(size: 11, weight: .semibold, design: .monospaced))
                            }
                            .toggleStyle(.checkbox)
                            .disabled(i.imageMissing || i.planId == nil)
                            if i.imageMissing {
                                Text("镜像未就绪，先不推").font(.system(size: 10)).foregroundColor(Palette.red)
                            }
                        }
                    }
                    ForEach(edits) { e in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(e.repo)/\(e.file):\(e.line)").font(.system(size: 10)).foregroundColor(Palette.faint)
                            DiffLine(sign: "-", text: e.oldLine, color: Palette.red)
                            DiffLine(sign: "+", text: e.newLine, color: Palette.green)
                        }
                    }
                }
                .opacity(multi && !chosen(i) ? 0.4 : 1)
            }
            HStack {
                if let b = task.busy {
                    ProgressView().controlSize(.small)
                    Text("\(b)中…").font(.system(size: 11)).foregroundColor(Palette.faint)
                }
                Spacer()
                let some = selected.count < planned.count
                let push = Button { Task { await client.push(task, only: some ? selected : nil) } } label: {
                    Text(some ? "推送已选 \(selected.count)/\(planned.count)" : "确认推送")
                        .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(task.plan.id == nil || task.busy != nil || selected.isEmpty)
                .help(some ? "只推送勾选的：\(selected.map(\.app).joined(separator: "、"))" : "")
                if primary { push.keyboardShortcut(.return, modifiers: .command).help("⌘↩") } else { push }
            }
        }
    }
}

struct ImageLine: View {
    let check: ImageCheck
    let tag: String

    var body: some View {
        let short = { (s: String) in s.components(separatedBy: "/").last ?? s }
        HStack(spacing: 4) {
            switch check.status {
            case "ok":
                Image(systemName: "shippingbox.fill").foregroundColor(Palette.green)
                Text("镜像都在").foregroundColor(Palette.green)
            case "missing":
                Image(systemName: "shippingbox").foregroundColor(Palette.red)
                Text("镜像不存在：\(check.missing.map { "\(short($0)):\(tag)" }.joined(separator: "、"))，构建完成后自动解锁")
                    .foregroundColor(Palette.red)
            case "unknown":
                Image(systemName: "questionmark.square.dashed").foregroundColor(Palette.faint)
                Text("镜像未检查：\(check.detail ?? "")").foregroundColor(Palette.faint)
            default:
                ProgressView().controlSize(.mini)
                Text("检查镜像…").foregroundColor(Palette.faint)
            }
        }
        .font(.system(size: 10))
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct DiffLine: View {
    let sign: String
    let text: String
    let color: Color
    var body: some View {
        Text("\(sign) \(text.trimmingCharacters(in: .whitespaces))")
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.08))
            .textSelection(.enabled)
    }
}

// MARK: - ② argo

struct ArgoSection: View {
    @ObservedObject var client: Client
    let task: RTask
    let item: Item
    @State private var ack = false

    private var unexpected: Int { item.diff?.diff.unexpected ?? 0 }
    private var canSync: Bool { item.diff != nil && item.busy == nil && !item.imageMissing && (unexpected == 0 || ack) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.5)
            HStack {
                Text("② Argo · \(item.app)").font(.system(size: 11, weight: .bold)).foregroundColor(Palette.faint)
                if let a = item.argo {
                    Text("\(a.sync ?? "?") · \(a.health ?? "?")").font(.system(size: 10)).foregroundColor(Palette.faint)
                }
            }
            if let b = item.busy {
                HStack { ProgressView().controlSize(.small); Text("\(b)中…").font(.system(size: 11)).foregroundColor(Palette.faint) }
            }
            if let d = item.diff, item.state == "pushed" {
                DiffView(entry: d)
            } else if item.state == "pushed", item.busy == nil {
                Button("计算 Argo diff") { Task { await client.diff(task, item) } }
            }
            if let e = item.error {
                Text(e).font(.system(size: 11)).foregroundColor(Palette.red).textSelection(.enabled)
            }
            if item.state == "pushed" {
                HStack {
                    if item.diff != nil {
                        Button("重算") { Task { await client.diff(task, item) } }.buttonStyle(.borderless).font(.system(size: 11))
                    }
                    Spacer()
                    if unexpected > 0 {
                        Toggle("已看过意外变更", isOn: $ack).toggleStyle(.checkbox).font(.system(size: 11))
                    }
                    HoldButton(title: "按住同步", enabled: canSync) { Task { await client.sync(task, item) } }
                }
            }
            if let s = item.sync { SyncView(sync: s, tag: item.tag) }
        }
    }
}

struct DiffView: View {
    let entry: DiffEntry
    @State private var open = Set<String>()

    var body: some View {
        let d = entry.diff
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("@\(String(entry.rev.prefix(8)))").font(.system(size: 10, design: .monospaced)).foregroundColor(Palette.faint)
                let imgs = d.resources.filter { $0.flag == "image" }.count
                Text("镜像变更 \(imgs)").font(.system(size: 10)).foregroundColor(Palette.green)
                if (d.unexpected ?? 0) > 0 {
                    Text("意外变更 \(d.unexpected!)").font(.system(size: 10, weight: .bold)).foregroundColor(Palette.orange)
                }
            }
            if d.resources.isEmpty {
                Text("Argo 没有差异").font(.system(size: 11)).foregroundColor(Palette.faint)
            }
            ForEach(d.resources) { r in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        icon(r)
                        Text("\(r.kind)/\(r.name)").font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(summary(r)).font(.system(size: 10, design: .monospaced)).foregroundColor(Palette.faint).lineLimit(1)
                        if r.flag != "image" {
                            Image(systemName: open.contains(r.id) ? "chevron.down" : "chevron.right").font(.system(size: 9))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if open.contains(r.id) { open.remove(r.id) } else { open.insert(r.id) } }
                    if open.contains(r.id) {
                        let lines = (r.action == "modify" ? (r.unexpected ?? []) : r.lines)
                        ForEach(Array(lines.prefix(40).enumerated()), id: \.offset) { e in
                            Text(e.element).font(.system(size: 10, design: .monospaced))
                                .foregroundColor(e.element.hasPrefix("<") ? Palette.red : Palette.green)
                                .lineLimit(1).truncationMode(.tail).textSelection(.enabled)
                        }
                        if lines.count > 40 {
                            Text("… 另 \(lines.count - 40) 行").font(.system(size: 10)).foregroundColor(Palette.faint)
                        }
                    }
                }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.03)))
    }

    @ViewBuilder private func icon(_ r: Res) -> some View {
        switch r.flag {
        case "image": Image(systemName: "circle.fill").font(.system(size: 6)).foregroundColor(Palette.green)
        case "create": Image(systemName: "plus.square").font(.system(size: 10)).foregroundColor(Palette.orange)
        case "delete": Image(systemName: "minus.square.fill").font(.system(size: 10)).foregroundColor(Palette.red)
        default: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundColor(Palette.orange)
        }
    }

    private func summary(_ r: Res) -> String {
        var parts: [String] = []
        let pairs = zip(r.images.old, r.images.new).map { "\($0.imageTag)→\($1.imageTag)" }
        if !pairs.isEmpty { parts.append(pairs.joined(separator: " ")) }
        if r.action == "create" { parts.append("新建") }
        if r.action == "delete" { parts.append("删除") }
        if !r.replicas.old.isEmpty || !r.replicas.new.isEmpty {
            parts.append("副本 \(r.replicas.old.joined(separator: "/").ifEmpty("∅"))→\(r.replicas.new.joined(separator: "/").ifEmpty("∅"))")
        }
        let other = r.unexpected?.count ?? 0
        if r.flag == "other" && other > 0 { parts.append("\(other) 行") }
        return parts.joined(separator: " · ")
    }
}

extension String {
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
}

struct SyncView: View {
    let sync: SyncInfo
    let tag: String

    static func describe(_ p: Progress) -> String {
        var parts: [String] = []
        if let ph = p.phase { parts.append(ph) }
        if let h = p.health { parts.append(h) }
        let w = (p.workloads ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        if !w.isEmpty { parts.append(w.joined(separator: " ")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let p = sync.progress
        HStack(spacing: 6) {
            switch sync.result {
            case "ok": Label("已上线 \(tag)", systemImage: "checkmark.seal.fill").foregroundColor(Palette.green)
            case "failed": Label("同步失败", systemImage: "xmark.octagon.fill").foregroundColor(Palette.red)
            case "degraded": Label("同步后 Degraded", systemImage: "exclamationmark.triangle.fill").foregroundColor(Palette.orange)
            case "timeout": Label("30 分钟未完成", systemImage: "clock.badge.exclamationmark").foregroundColor(Palette.orange)
            default:
                ProgressView().controlSize(.small)
                Text("同步中").foregroundColor(Palette.blue)
            }
            Spacer()
            if let p {
                Text(Self.describe(p)).font(.system(size: 10, design: .monospaced)).foregroundColor(Palette.faint)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        if let m = p?.message, sync.result == "failed" || sync.result == "degraded" {
            Text(m).font(.system(size: 10)).foregroundColor(Palette.red).textSelection(.enabled)
        }
    }
}

/// Press and hold for a second to fire; a fill shows progress. For actions that touch production.
struct HoldButton: View {
    let title: String
    let enabled: Bool
    let action: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(GeometryReader { g in
                ZStack(alignment: .leading) {
                    Palette.blue
                    Palette.green.frame(width: g.size.width * progress)
                }
            })
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .opacity(enabled ? 1 : 0.4)
            .onLongPressGesture(minimumDuration: 1.0, maximumDistance: 30, pressing: { pressing in
                guard enabled else { return }
                withAnimation(pressing ? .linear(duration: 1.0) : .easeOut(duration: 0.15)) { progress = pressing ? 1 : 0 }
            }, perform: {
                guard enabled else { return }
                progress = 0
                action()
            })
            .help(enabled ? "按住 1 秒同步到生产" : "先计算 Argo diff（有意外变更时需勾选确认）")
    }
}

// MARK: - manual correction

struct OverrideForm: View {
    @ObservedObject var client: Client
    let task: RTask
    let apps: [String]
    let done: () -> Void
    @State private var rows: [Row] = []

    struct Row: Identifiable {
        let id = UUID()
        var app: String
        var tag: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(task.status == "needs_input" ? "AI 没识别出要发的应用，请手动填写" : "纠正要发的应用和 tag")
                .font(.system(size: 11, weight: .semibold)).foregroundColor(Palette.orange)
            ForEach($rows) { $r in
                HStack {
                    Picker("", selection: $r.app) { ForEach(apps, id: \.self) { Text($0).tag($0) } }
                        .labelsHidden().frame(width: 230)
                    TextField("tag", text: $r.tag).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    Button { rows.removeAll { $0.id == r.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            HStack {
                Button { rows.append(Row(app: apps.first ?? "", tag: "")) } label: { Label("添加", systemImage: "plus") }
                    .buttonStyle(.borderless).font(.system(size: 11))
                Spacer()
                if task.isOverride {
                    Button("恢复 AI 结果") { Task { await client.override(task, nil); done() } }.font(.system(size: 11))
                }
                Button("重新识别") { Task { await client.reextract(task); done() } }.font(.system(size: 11))
                Button("保存") {
                    let rel = rows.filter { !$0.tag.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map { ($0.app, $0.tag.trimmingCharacters(in: .whitespaces)) }
                    Task { await client.override(task, rel); done() }
                }
                .buttonStyle(.borderedProminent).font(.system(size: 11))
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.orange.opacity(0.07)))
        .onAppear {
            rows = task.items.map { Row(app: $0.app, tag: $0.tag) }
            if rows.isEmpty { rows = [Row(app: apps.first ?? "", tag: "")] }
        }
    }
}
