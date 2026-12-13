// VMShare 메뉴 막대 앱 — 화면 위쪽 메뉴 막대에서 '맥 ↔ Windows 가상 머신' 파일 옮기기를 한눈에.
//
// 이 앱은 버튼과 화면만 맡습니다. 실제로 옮기는 일은 설치된 vmshare.sh가 그대로 합니다.
//   • 암호를 읽거나 저장하지 않습니다 (vmshare.sh가 키체인에서 직접 읽음).
//   • 네트워크를 쓰지 않습니다.
//   • 끌어 놓은 파일은 원본을 옮기지 않고 '윈도우로 보내기' 폴더에 복사만 합니다.
//   • 파일 이름은 이 창 안에서만 보여 주고, 알림에는 넣지 않습니다.
// 빌드: src/app/build.sh (install.sh가 실행)

import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 경로

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let appSupport = home.appendingPathComponent("Library/Application Support/VMShare")
    static let engine = appSupport.appendingPathComponent("vmshare.sh")
    static let log = home.appendingPathComponent("Library/Logs/VMShare.log")
    static let errLog = home.appendingPathComponent("Library/Logs/VMShare.err.log")
}

// MARK: - 상태

enum VMState: Equatable { case checking, on, off, unknown, notInstalled }

struct RunResult: Equatable {
    enum Kind { case done, stopped, unknown }
    var kind: Kind
    var sent = 0, got = 0, left = 0, waiting = 0
    var message: String
}

enum Phase: Equatable {
    case idle
    case copying(Int)
    case running(Date)
    case finished(RunResult)
}

@MainActor
final class Model: ObservableObject {
    @Published var vm: VMState = .checking
    @Published var macPending = 0
    @Published var phase: Phase = .idle
    @Published var arrived: [URL] = []
    @Published var badge = 0
    @Published var notice: String?
    @Published var loginItem = false

    private(set) var macRoot = Paths.home.appendingPathComponent("VMShare")
    var macOut: URL { macRoot.appendingPathComponent("윈도우로 보내기") }
    var macIn: URL { macRoot.appendingPathComponent("윈도우에서 온 파일") }
    var resultFile: URL { macRoot.appendingPathComponent(".vmshare/last-result") }

    private var timer: Timer?
    private var lastStatus = Date.distantPast
    private var statusBusy = false
    private var panelWasVisible = false

    var isRunning: Bool {
        switch phase { case .copying, .running: return true; default: return false }
    }

    init() {
        loginItem = SMAppService.mainApp.status == .enabled
        removeLeftoverCopies()
        refreshLocal()
        refreshStatus()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    // 창이 열려 있을 때만 Windows 상태를 묻습니다 (평소에는 아무것도 하지 않음)
    private func tick() {
        let visible = NSApp.windows.contains { $0.isVisible && $0.isKeyWindow }
        if visible && !panelWasVisible {
            badge = 0
            lastStatus = .distantPast
        }
        panelWasVisible = visible
        guard visible else { return }
        refreshLocal()
        if !isRunning && Date().timeIntervalSince(lastStatus) > 8 { refreshStatus() }
    }

    // 앱이 복사 도중 꺼졌을 때 남은 숨김 사본(.vmshare-copy-…) 정리 — 원본이 아니라 이 앱이 만든 사본만
    private func removeLeftoverCopies() {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: macOut, includingPropertiesForKeys: nil, options: [])) ?? []
        for u in items where u.lastPathComponent.hasPrefix(".vmshare-copy-") {
            try? FileManager.default.removeItem(at: u)
        }
    }

    func refreshLocal() {
        macPending = Self.visibleItems(in: macOut).count
    }

    static func visibleItems(in dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [])) ?? []
        return items.filter {
            let n = $0.lastPathComponent
            return !n.hasPrefix(".") && !n.hasPrefix("~$") && n != "Thumbs.db" && n != "desktop.ini"
        }
    }

    func refreshStatus() {
        guard !statusBusy else { return }
        guard FileManager.default.isReadableFile(atPath: Paths.engine.path) else {
            vm = .notInstalled; return
        }
        statusBusy = true
        lastStatus = Date()
        if vm == .notInstalled || vm == .unknown { vm = .checking }
        DispatchQueue.global(qos: .utility).async {
            let out = Self.runEngine(["--status"], captureOutput: true)
            DispatchQueue.main.async {
                self.statusBusy = false
                var state = VMState.unknown
                for line in out.split(separator: "\n") {
                    if line == "vm=on" { state = .on }
                    if line == "vm=off" { state = .off }
                    if line.hasPrefix("mac_root=") {
                        let p = String(line.dropFirst("mac_root=".count))
                        if p.hasPrefix(Paths.home.path + "/") { self.macRoot = URL(fileURLWithPath: p) }
                    }
                }
                self.vm = state
                self.refreshLocal()
            }
        }
    }

    // vmshare.sh 실행 (zsh -f: ~/.zshenv가 끼어들지 않도록). 출력은 필요할 때만 받음
    nonisolated static func runEngine(_ args: [String], captureOutput: Bool, token: String? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-f", Paths.engine.path] + args
        if let token {   // 이번 실행의 결과인지 알아보는 표시 (영문·숫자만)
            var env = ProcessInfo.processInfo.environment
            env["VMSHARE_RUN_TOKEN"] = token
            p.environment = env
        }
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = captureOutput ? pipe : FileHandle.nullDevice
        if let err = FileHandle(forWritingAtPath: Paths.errLog.path) {
            err.seekToEndOfFile()
            p.standardError = err
        } else {
            p.standardError = FileHandle.nullDevice
        }
        do { try p.run() } catch { return "" }
        var data = Data()
        if captureOutput { data = pipe.fileHandleForReading.readDataToEndOfFile() }
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: 지금 옮기기

    func runNow() {
        guard !isRunning else { return }
        guard FileManager.default.isReadableFile(atPath: Paths.engine.path) else {
            vm = .notInstalled; return
        }
        notice = nil
        let before = Set(Self.visibleItems(in: macIn).map(\.lastPathComponent))
        let start = Date()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        phase = .running(start)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Self.runEngine(["--once"], captureOutput: false, token: token)
            DispatchQueue.main.async { self.finish(before: before, token: token) }
        }
    }

    private func finish(before: Set<String>, token: String) {
        let now = Self.visibleItems(in: macIn)
        arrived = now.filter { !before.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let result = readResult(token: token)
        phase = .finished(result)
        let visible = NSApp.windows.contains { $0.isVisible && $0.isKeyWindow }
        if !visible { badge = max(arrived.count, result.left + result.waiting > 0 ? 1 : 0) }
        refreshLocal()
        lastStatus = .distantPast
    }

    private func readResult(token: String) -> RunResult {
        guard let text = try? String(contentsOf: resultFile, encoding: .utf8) else {
            return RunResult(kind: .unknown, message: "결과를 확인하지 못했어요. 작동 기록을 봐 주세요.")
        }
        var kv: [String: String] = [:]
        for line in text.split(separator: "\n") {
            if let i = line.firstIndex(of: "=") {
                kv[String(line[..<i])] = String(line[line.index(after: i)...])
            }
        }
        // 이번 실행이 남긴 결과인지 확인 (이전 결과를 잘못 보여 주지 않도록)
        guard kv["token"] == token else {
            return RunResult(kind: .unknown, message: "결과를 확인하지 못했어요. 이미 옮기는 중이었다면 잠시 뒤 다시 눌러 주세요.")
        }
        var r = RunResult(kind: kv["result"] == "done" ? .done : .stopped, message: kv["message"] ?? "")
        r.sent = Int(kv["sent"] ?? "") ?? 0
        r.got = Int(kv["got"] ?? "") ?? 0
        r.left = Int(kv["left"] ?? "") ?? 0
        r.waiting = Int(kv["waiting"] ?? "") ?? 0
        return r
    }

    func backToIdle() {
        phase = .idle
        arrived = []
        notice = nil
    }

    // MARK: 끌어 놓기 → '윈도우로 보내기'에 복사 (원본은 그대로)

    // 끌어 놓은 항목을 받지 않을 이유 (nil이면 받음)
    //  • VMShare 폴더 자체, 그 안의 것, 그 폴더를 품은 위쪽 폴더(홈 폴더 등) — 자기 안으로 끝없이 복사되지 않도록
    //  • 바로가기(링크), 그리고 vmshare.sh가 보내지 않는 이름(숨김·임시·시스템 파일) — 보내기 폴더에 영원히 남지 않도록
    nonisolated static func refusal(for src: URL, root: URL) -> String? {
        let isLink = (try? src.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
        if isLink { return "바로가기" }
        let norm = { (u: URL) in u.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() }
        let p = norm(src), r = norm(root)
        if p == r || p.hasPrefix(r + "/") || r.hasPrefix(p == "/" ? "/" : p + "/") { return "VMShare 폴더와 겹치는 항목" }
        if skippedByEngine(src.lastPathComponent) { return "보낼 수 없는 이름(숨김·임시 파일)" }
        return nil
    }

    // vmshare.sh의 skip_top·is_junk·is_temp와 같은 규칙 (대소문자도 엔진과 같게)
    nonisolated static func skippedByEngine(_ n: String) -> Bool {
        if n.hasPrefix(".") || n.hasPrefix("~$") { return true }
        if ["Thumbs.db", "desktop.ini", "Desktop.ini"].contains(n) { return true }
        return [".crdownload", ".part", ".partial", ".download", ".tmp", ".TMP", ".temp"].contains { n.hasSuffix($0) }
    }

    func accept(_ urls: [URL]) {
        guard !isRunning, !urls.isEmpty else { return }
        let out = macOut
        let root = macRoot
        phase = .copying(urls.count)
        notice = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            var copied = 0
            var skipped: [String] = []
            var reasons = Set<String>()
            try? fm.createDirectory(at: out, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            for src in urls {
                if let why = Self.refusal(for: src, root: root) {
                    skipped.append(src.lastPathComponent); reasons.insert(why); continue
                }
                if !fm.fileExists(atPath: src.path) { skipped.append(src.lastPathComponent); continue }
                // 숨김 이름으로 복사한 뒤 한 번에 이름을 바꿔 들여놓음 → 덜 복사된 파일이 보이지 않음
                let tmp = out.appendingPathComponent(".vmshare-copy-\(UUID().uuidString)")
                do {
                    try fm.copyItem(at: src, to: tmp)
                } catch {
                    try? fm.removeItem(at: tmp)
                    skipped.append(src.lastPathComponent); continue
                }
                var placed = false
                for n in 1...999 {
                    let dest = out.appendingPathComponent(Self.numbered(src.lastPathComponent, n))
                    if fm.fileExists(atPath: dest.path) { continue }
                    if (try? fm.moveItem(at: tmp, to: dest)) != nil { placed = true; break }
                }
                if placed { copied += 1 } else { try? fm.removeItem(at: tmp); skipped.append(src.lastPathComponent) }
            }
            let (copiedN, skippedN) = (copied, skipped.count)
            let why = reasons.isEmpty ? "복사하지 못함" : reasons.sorted().joined(separator: ", ")
            DispatchQueue.main.async {
                self.phase = .idle
                self.refreshLocal()
                if skippedN > 0 {
                    self.notice = "\(skippedN)개는 넣지 못했어요 (\(why))"
                }
                if copiedN > 0 { self.runNow() }
            }
        }
    }

    nonisolated static func numbered(_ name: String, _ n: Int) -> String {
        if n == 1 { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        return ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
    }

    // MARK: 기타

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    // 프로그램·스크립트는 버튼 한 번으로 실행되지 않도록 [열기] 대신 Finder에서 보여 주기만 함
    nonisolated static func isRunnable(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["app", "command", "tool", "terminal", "sh", "zsh", "bash", "py", "pl", "rb", "scpt", "applescript",
            "workflow", "pkg", "mpkg", "dmg", "jar", "exe", "bat", "cmd", "ps1", "vbs", "js"].contains(ext) { return true }
        if let t = UTType(filenameExtension: ext),
           t.conforms(to: .executable) || t.conforms(to: .application) || t.conforms(to: .script) { return true }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
           FileManager.default.isExecutableFile(atPath: url.path) { return true }
        return false
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func openLog() {
        let console = URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")
        NSWorkspace.shared.open([Paths.log], withApplicationAt: console,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            notice = "로그인 항목을 바꾸지 못했어요. 시스템 설정 › 일반 › 로그인 항목에서 바꿀 수 있어요."
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - 색

extension Color {
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Palette {
    // 맥 = 청록, Windows = 보라
    static let macBg = Color(light: NSColor(hex: 0xE1F5EE), dark: NSColor(hex: 0x085041))
    static let macFg = Color(light: NSColor(hex: 0x085041), dark: NSColor(hex: 0xE1F5EE))
    static let macSub = Color(light: NSColor(hex: 0x0F6E56), dark: NSColor(hex: 0x9FE1CB))
    static let macAccent = Color(hex: 0x1D9E75)
    static let winBg = Color(light: NSColor(hex: 0xEEEDFE), dark: NSColor(hex: 0x3C3489))
    static let winFg = Color(light: NSColor(hex: 0x3C3489), dark: NSColor(hex: 0xEEEDFE))
    static let winSub = Color(light: NSColor(hex: 0x534AB7), dark: NSColor(hex: 0xCECBF6))
}

// MARK: - 화면

struct PanelView: View {
    @EnvironmentObject var m: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            sides
            content
            if let n = m.notice {
                Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    // 제목과 Windows 상태
    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text("VMShare").font(.system(size: 15, weight: .semibold))
                Text("맥 ↔ Windows 가상 머신 파일 옮기기").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            statusPill
        }
    }

    private var statusPill: some View {
        let (text, color): (String, Color) = {
            switch m.vm {
            case .on: return ("Windows 켜짐", .green)
            case .off: return ("Windows 꺼짐", .orange)
            case .checking: return ("확인 중…", .secondary)
            case .unknown: return ("상태 모름", .secondary)
            case .notInstalled: return ("설치 필요", .red)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color == .secondary ? Color.secondary : color)
        .help("창을 열 때마다 확인해요")
    }

    // 맥 ⇄ Windows 두 칸
    private var sides: some View {
        HStack(spacing: 6) {
            side(icon: "laptopcomputer", title: "맥",
                 sub: m.macPending > 0 ? "보낼 파일 \(m.macPending)개" : "보낼 파일 없음",
                 bg: Palette.macBg, fg: Palette.macFg, subColor: Palette.macSub) { m.open(m.macOut) }
                .help("‘윈도우로 보내기’ 폴더 열기")
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
            side(icon: "pc", title: "Windows", sub: "‘맥으로 보내기’ 폴더",
                 bg: Palette.winBg, fg: Palette.winFg, subColor: Palette.winSub) { m.open(m.macIn) }
                .help("Windows에서는 VMShare\\맥으로 보내기 폴더에 넣으세요. 누르면 맥의 ‘윈도우에서 온 파일’ 폴더가 열려요")
        }
    }

    private func side(icon: String, title: String, sub: String, bg: Color, fg: Color, subColor: Color,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 22))
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(sub).font(.system(size: 11)).foregroundStyle(subColor).lineLimit(1)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(bg, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var content: some View {
        switch m.phase {
        case .idle:
            if m.vm == .notInstalled {
                notInstalled
            } else {
                DropZone()
                bigButton("지금 옮기기", primary: true) { m.runNow() }
                    .keyboardShortcut(.defaultAction)
            }
        case .copying(let n):
            progress(title: "보낼 준비 중…", sub: "\(n)개를 ‘윈도우로 보내기’에 복사하고 있어요")
        case .running(let start):
            TimelineView(.periodic(from: start, by: 1)) { ctx in
                progress(title: "옮기는 중…",
                         sub: "보통 10~30초 걸려요 · \(Int(ctx.date.timeIntervalSince(start)))초")
            }
        case .finished(let r):
            ResultView(result: r)
        }
    }

    private var notInstalled: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("VMShare가 아직 설치되지 않았어요", systemImage: "exclamationmark.triangle")
                .font(.system(size: 13, weight: .semibold))
            Text("터미널에서 VMShare 폴더의 src로 가서 ‘zsh install.sh’를 실행해 주세요.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func progress(title: String, sub: String) -> some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.regular)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(sub).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 22)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button { m.open(m.macOut) } label: { Label("보내기 폴더", systemImage: "folder") }
            Button { m.open(m.macIn) } label: { Label("받은 파일", systemImage: "tray.and.arrow.down") }
            Spacer()
            Menu {
                Toggle("로그인할 때 자동으로 열기", isOn: Binding(get: { m.loginItem },
                                                         set: { _ in m.toggleLoginItem() }))
                Button("작동 기록 보기") { m.openLog() }
                Button("Windows 상태 다시 확인") { m.refreshStatus() }
                Divider()
                Button("VMShare 끝내기") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

func bigButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title).font(.system(size: 15, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: 38)
    }
    .buttonStyle(BigButtonStyle(primary: primary))
}

struct BigButtonStyle: ButtonStyle {
    var primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(primary ? Color.white : Color.primary)
            .background(primary ? Color.accentColor : Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
    }
}

// 파일을 끌어 놓는 자리
struct DropZone: View {
    @EnvironmentObject var m: Model
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 22)).foregroundStyle(Palette.macAccent)
            Text(targeted ? "놓으면 Windows로 보내요" : "여기에 파일을 끌어 놓으면\nWindows로 보내요")
                .multilineTextAlignment(.center)
                .font(.system(size: 13)).foregroundStyle(targeted ? Palette.macFg : Color.secondary)
            Text("원본은 그대로 두고 복사해서 보내요")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .background(targeted ? Palette.macBg : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Palette.macAccent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            let group = DispatchGroup()
            let box = URLBox()
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url, url.isFileURL { box.add(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { m.accept(box.all) }
            return true
        }
    }
}

final class URLBox: @unchecked Sendable {   // 끌어 놓은 항목 모으기 (여러 스레드에서 들어옴 → 잠금)
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

// 옮긴 뒤 결과
struct ResultView: View {
    @EnvironmentObject var m: Model
    let result: RunResult

    private var ok: Bool { result.kind == .done && result.left == 0 && result.waiting == 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 34)).foregroundStyle(color)
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity).padding(.top, 4)

            if !m.arrived.isEmpty {
                Text("방금 도착 (맥)").font(.system(size: 11)).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(m.arrived.prefix(5), id: \.self) { url in
                        Divider()
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable().frame(width: 18, height: 18)
                            Text(url.lastPathComponent).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if Model.isRunnable(url) {
                                Button("Finder에서 보기") { m.reveal(url) }.buttonStyle(.borderless).font(.system(size: 12))
                                    .help("프로그램·스크립트는 바로 열지 않아요. 믿을 수 있는 파일인지 먼저 확인하세요")
                            } else {
                                Button("열기") { m.open(url) }.buttonStyle(.borderless).font(.system(size: 12))
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    if m.arrived.count > 5 {
                        Divider()
                        Text("외 \(m.arrived.count - 5)개").font(.system(size: 12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                    }
                }
            }
            if result.waiting > 0 {
                Label("\(result.waiting)개는 Windows에서 열려 있어 기다려요. 닫은 뒤 다시 눌러 주세요.",
                      systemImage: "lock")
                    .font(.system(size: 12)).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                if !m.arrived.isEmpty {
                    bigButton("받은 파일 보기", primary: false) {
                        if let f = m.arrived.first { m.reveal(f) } else { m.open(m.macIn) }
                    }
                }
                bigButton(result.kind == .done ? "확인" : "다시 해 보기", primary: true) {
                    if result.kind == .done { m.backToIdle() } else { m.backToIdle(); m.runNow() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var icon: String {
        switch result.kind {
        case .done: return ok ? "checkmark.circle" : "exclamationmark.circle"
        case .stopped: return "pause.circle"
        case .unknown: return "questionmark.circle"
        }
    }
    private var color: Color {
        switch result.kind {
        case .done: return ok ? .green : .orange
        default: return .orange
        }
    }
    private var title: String {
        switch result.kind {
        case .done:
            if result.sent + result.got == 0 { return ok ? "새로 옮길 파일이 없어요" : "옮기지 못한 파일이 있어요" }
            return ok ? "다 옮겼어요" : "일부만 옮겼어요"
        case .stopped: return "옮기지 못했어요"
        case .unknown: return "결과를 모르겠어요"
        }
    }
    private var subtitle: String {
        switch result.kind {
        case .done:
            var parts: [String] = []
            if result.sent > 0 { parts.append("Windows로 \(result.sent)개") }
            if result.got > 0 { parts.append("맥으로 \(result.got)개") }
            var s = parts.joined(separator: " · ")
            if result.left > 0 { s += (s.isEmpty ? "" : "\n") + "아직 옮기지 못한 항목 \(result.left)개 (작동 기록 참고)" }
            if result.sent > 0 { s += (s.isEmpty ? "" : "\n") + "보낸 원본은 ‘보낸 파일 보관함’에 잠시 보관돼요" }
            return s.isEmpty ? "양쪽 보내기 폴더가 비어 있어요" : s
        default:
            return result.message
        }
    }
}

// 메뉴 막대 아이콘 (도착했는데 아직 보지 않은 개수가 있으면 숫자를 함께 보여 줌)
struct MenuLabel: View {
    @ObservedObject var m: Model
    var body: some View {
        if m.isRunning {
            Image(systemName: "arrow.triangle.2.circlepath")
        } else if m.badge > 0 {
            HStack(spacing: 2) {
                Image(systemName: "arrow.left.arrow.right")
                Text("\(m.badge)")
            }
        } else {
            Image(systemName: "arrow.left.arrow.right")
        }
    }
}

#if !VMSHARE_SNAPSHOT   // 화면 확인용 빌드(-D VMSHARE_SNAPSHOT)에서는 앱 대신 그림만 그림
@main
struct VMShareBarApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            MenuLabel(m: model)
        }
        .menuBarExtraStyle(.window)
    }
}
#endif
