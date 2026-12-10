// SudoWoodo for macOS - fingerprint manager for the Synaptics FS7606 (06cb:00e9).
// List / enroll / test / delete prints stored on the sensor, and control fingerprint sudo.
// Driver: ../fp_bmkt.c (plaintext BMKT over IOKit). PAM module: ../pam_sudowoodo.c.
import SwiftUI
import AppKit

let FINGERS = ["", "left-thumb", "left-index", "left-middle", "left-ring", "left-little",
               "right-thumb", "right-index", "right-middle", "right-ring", "right-little"]
let ALLOWED = "/usr/local/etc/sudowoodo/allowed"
let MODULE = "/usr/local/lib/pam/pam_sudowoodo.so"
let SUDO_LOCAL = "/etc/pam.d/sudo_local"

// The FS7606 can't list its own prints (0x71 is unsupported), so we keep the list of ids we know,
// like fprintd does. Shared with the CLI: ~/Library/Application Support/SudoWoodo/prints.txt
enum Registry {
    static var url: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SudoWoodo")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("prints.txt")
    }
    static func load(user: String) -> [String] {
        if let t = try? String(contentsOf: url, encoding: .utf8) {
            return t.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        // first run: seed from the sudo allowed list
        let a = (try? String(contentsOfFile: ALLOWED, encoding: .utf8)) ?? ""
        let ids = a.split(separator: "\n").compactMap { l -> String? in
            let f = l.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first?.split(separator: " ") ?? []
            return f.count == 2 && String(f[0]) == user ? String(f[1]) : nil
        }
        save(ids); return ids
    }
    static func save(_ ids: [String]) { try? (ids.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8) }
    static func add(_ id: String, user: String) { var l = load(user: user); if !l.contains(id) { l.append(id); save(l) } }
    static func remove(_ id: String, user: String) { save(load(user: user).filter { $0 != id }) }
}

struct Print: Identifiable, Hashable {
    let uid: String; let slot: Int32
    var id: String { uid }
    var finger: String {
        let parts = uid.split(separator: "-")
        if parts.count > 2, let n = Int(parts[2]), n >= 1, n <= 10 { return FINGERS[n] }
        return "unknown finger"
    }
    var pretty: String { finger.replacingOccurrences(of: "-", with: " ").capitalized }
    var owner: String { uid.split(separator: "-").dropFirst(4).joined(separator: "-") }
}

// Bridges C callbacks (msg/progress) to Swift closures.
final class CallbackBox: @unchecked Sendable {
    let msg: (String) -> Void; let prog: (Int) -> Void
    init(msg: @escaping (String) -> Void, prog: @escaping (Int) -> Void) { self.msg = msg; self.prog = prog }
}
private let cMsg: fpb_msg_fn = { ctx, text in
    guard let ctx, let text else { return }
    Unmanaged<CallbackBox>.fromOpaque(ctx).takeUnretainedValue().msg(String(cString: text))
}
private let cProg: fpb_progress_fn = { ctx, p in
    guard let ctx else { return }
    Unmanaged<CallbackBox>.fromOpaque(ctx).takeUnretainedValue().prog(Int(p))
}

func errText(_ r: Int32) -> String {
    switch Int(r) {
    case Int(FPB_NOMATCH): return "No match"
    case Int(FPB_TIMEOUT): return "Timed out: no finger"
    case Int(FPB_NODEV): return "Sensor not available (missing, or in use by sudo right now)"
    case Int(FPB_FULL): return "The sensor's storage is full"
    case Int(FPB_NOTFOUND): return "No prints stored"
    case Int(FPB_FAILED): return "The sensor reported a failure"
    case Int(FPB_UNSUPPORTED): return "Not supported by this sensor's firmware"
    default: return "Protocol error talking to the sensor (\(r))"
    }
}

@MainActor final class Model: ObservableObject {
    @Published var prints: [Print] = []
    @Published var allowed: Set<String> = []
    @Published var status = "Ready"
    @Published var progress: Double? = nil
    @Published var busy = false
    @Published var sudoEnabled = false
    @Published var moduleInstalled = false
    let user = NSUserName()
    private let worker = DispatchQueue(label: "org.sudowoodo.sensor")

    // Runs one sensor session off the main thread.
    private func session(_ label: String, _ body: @escaping @Sendable (OpaquePointer, CallbackBox) -> String) {
        guard !busy else { return }
        busy = true; status = label; progress = nil
        let box = CallbackBox(msg: { t in Task { @MainActor in self.status = t } },
                              prog: { p in Task { @MainActor in self.progress = Double(p) / 100 } })
        worker.async {
            var dev: OpaquePointer? = nil
            let r = fpb_open(&dev, 0)
            var result: String
            if r != 0 || dev == nil { result = errText(r) }
            else { result = body(dev!, box); fpb_close(dev) }
            Task { @MainActor in self.busy = false; self.progress = nil; self.status = result; self.refreshFiles() }
        }
    }

    @Published var capacity = ""
    func refresh() {
        refreshFiles()
        prints = Registry.load(user: user).map { Print(uid: $0, slot: 1) }
        session("Checking the sensor…") { dev, _ in
            var total: Int32 = 0, empty: Int32 = 0
            if fpb_capacity(dev, &total, &empty) == 0 {
                Task { @MainActor in self.capacity = "Sensor storage: \(total - empty) of \(total) slots used" }
            }
            return "Ready. Prints enrolled elsewhere show up after you test them once."
        }
    }

    func enroll(finger: Int) {
        var uid = [CChar](repeating: 0, count: 128)
        fpb_make_uid(&uid, 128, Int32(finger), user)
        let id = String(cString: uid)
        session("Touch the sensor with your \(FINGERS[finger].replacingOccurrences(of: "-", with: " ")), lift, repeat…") { dev, box in
            let ctx = Unmanaged.passUnretained(box).toOpaque()
            let r = id.withCString { fpb_enroll(dev, $0, 20, cMsg, cProg, ctx) }
            _ = box
            if r == 1 { Task { @MainActor in Registry.add(id, user: self.user) } }
            return r == 1 ? "Enrolled \(FINGERS[finger]). Turn on “sudo” for it to use it." : "Enroll failed: \(errText(r))"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitThenRefresh() }
    }
    private func waitThenRefresh() {
        if busy { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitThenRefresh() } }
        else { refreshFiles(); prints = Registry.load(user: user).map { Print(uid: $0, slot: 1) } }
    }

    func test() {
        session("Touch the sensor…") { dev, box in
            var uid = [CChar](repeating: 0, count: 128); var score: Int32 = 0
            let ctx = Unmanaged.passUnretained(box).toOpaque()
            let r = fpb_identify_s(dev, 15, 1, cMsg, ctx, &uid, 128, &score)
            _ = box
            if r == 1 {
                let p = Print(uid: String(cString: uid), slot: 1)
                Task { @MainActor in Registry.add(p.uid, user: self.user); self.prints = Registry.load(user: self.user).map { Print(uid: $0, slot: 1) } }
                return "Match: \(p.pretty) (score \(score / 100).\(String(format: "%02d", score % 100)))"
            }
            return errText(r)
        }
    }

    func delete(_ p: Print) {
        session("Deleting \(p.pretty)…") { dev, _ in
            let r = p.uid.withCString { fpb_delete(dev, p.slot, $0) }
            if r == 1 || r == Int32(FPB_NOTFOUND) { Task { @MainActor in Registry.remove(p.uid, user: self.user) } }
            return r == 1 ? "Deleted \(p.pretty)" : "Delete failed: \(errText(r))"
        }
        if allowed.contains(p.uid) { setAllowed(p, false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.waitThenRefresh() }
    }

    // --- files (read without privileges, write through an admin prompt) ---
    func refreshFiles() {
        moduleInstalled = FileManager.default.fileExists(atPath: MODULE)
        sudoEnabled = ((try? String(contentsOfFile: SUDO_LOCAL, encoding: .utf8)) ?? "").contains("pam_sudowoodo")
        let text = (try? String(contentsOfFile: ALLOWED, encoding: .utf8)) ?? ""
        allowed = Set(text.split(separator: "\n").compactMap { line -> String? in
            let l = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let f = l.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return f.count == 2 && String(f[0]) == user ? String(f[1]) : nil
        })
    }
    private func admin(_ shell: String, _ ok: String) {
        let esc = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var err: NSDictionary?
        NSAppleScript(source: "do shell script \"\(esc)\" with administrator privileges")?.executeAndReturnError(&err)
        status = err == nil ? ok : "Not changed (\((err?["NSAppleScriptErrorMessage"] as? String) ?? "cancelled"))"
        refreshFiles()
    }
    func setAllowed(_ p: Print, _ on: Bool) {
        let line = "\(user) \(p.uid)"
        let cmd = on
            ? "mkdir -p /usr/local/etc/sudowoodo && touch \(ALLOWED) && grep -qxF '\(line)' \(ALLOWED) || echo '\(line)' >> \(ALLOWED); chown root:wheel \(ALLOWED); chmod 644 \(ALLOWED)"
            : "grep -vxF '\(line)' \(ALLOWED) > /tmp/sw.$$; cat /tmp/sw.$$ > \(ALLOWED); rm -f /tmp/sw.$$"
        admin(cmd, on ? "\(p.pretty) can now be used for sudo" : "\(p.pretty) removed from sudo")
    }
    func setSudo(_ on: Bool) {
        guard moduleInstalled || !on else { status = "Install the PAM module first (install.sh)"; return }
        let cmd = on
            ? "printf '# sudo_local: local config file which survives system update and is included for sudo\\nauth       sufficient     \(MODULE)\\n' > \(SUDO_LOCAL).new && ( [ -f \(SUDO_LOCAL) ] && grep -v '^#' \(SUDO_LOCAL) | grep -v pam_sudowoodo >> \(SUDO_LOCAL).new || true ) && chmod 444 \(SUDO_LOCAL).new && mv \(SUDO_LOCAL).new \(SUDO_LOCAL)"
            : "grep -v pam_sudowoodo \(SUDO_LOCAL) > /tmp/sw.$$; if grep -q '^[^#]' /tmp/sw.$$; then cat /tmp/sw.$$ > \(SUDO_LOCAL); else rm -f \(SUDO_LOCAL); fi; rm -f /tmp/sw.$$"
        admin(cmd, on ? "Fingerprint sudo is ON" : "Fingerprint sudo is OFF (password only)")
    }
}

struct ContentView: View {
    @StateObject var m = Model()
    @State private var finger = 2
    @State private var confirmDelete: Print? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "touchid").font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("SudoWoodo").font(.title2.bold())
                    Text("Synaptics FS7606 fingerprint sensor").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button { m.refresh() } label: { Image(systemName: "arrow.clockwise") }.disabled(m.busy).help("Reload prints from the sensor")
            }

            GroupBox("Stored fingerprints") {
                if m.prints.isEmpty {
                    Text(m.busy ? "…" : "No known fingerprints. Use Test Finger to find prints enrolled in Ubuntu.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60)
                } else {
                    VStack(spacing: 0) {
                        ForEach(m.prints) { p in
                            HStack {
                                Image(systemName: "hand.raised.fingers.spread").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.pretty).font(.body.weight(.medium))
                                    Text(p.owner.isEmpty ? p.uid : "\(p.owner) · \(p.uid)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Toggle("sudo", isOn: Binding(get: { m.allowed.contains(p.uid) }, set: { m.setAllowed(p, $0) }))
                                    .toggleStyle(.switch).controlSize(.small).disabled(m.busy || p.owner != m.user)
                                    .help(p.owner == m.user ? "Allow this finger for sudo" : "Enrolled for another user")
                                Button(role: .destructive) { confirmDelete = p } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).disabled(m.busy)
                            }.padding(.vertical, 6)
                            if p != m.prints.last { Divider() }
                        }
                    }
                }
            }

            GroupBox("Add a fingerprint") {
                HStack {
                    Picker("Finger", selection: $finger) {
                        ForEach(1...10, id: \.self) { Text(FINGERS[$0].replacingOccurrences(of: "-", with: " ").capitalized).tag($0) }
                    }.frame(maxWidth: 240)
                    Spacer()
                    Button("Enroll…") { m.enroll(finger: finger) }.disabled(m.busy).keyboardShortcut("n")
                }
            }

            GroupBox("Test & sign-in") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Check which finger the sensor recognizes")
                        Spacer()
                        Button("Test Finger") { m.test() }.disabled(m.busy).keyboardShortcut("t")
                    }
                    Divider()
                    Toggle(isOn: Binding(get: { m.sudoEnabled }, set: { m.setSudo($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use fingerprint for sudo")
                            Text(m.moduleInstalled ? "Falls back to your password after 3 misses or 10 s. Not used over SSH."
                                                   : "PAM module not installed. Run install.sh first.").font(.caption).foregroundStyle(.secondary)
                        }
                    }.toggleStyle(.switch).disabled(m.busy)
                }
            }

            if !m.capacity.isEmpty { Text(m.capacity).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                if m.busy { ProgressView().controlSize(.small) }
                Text(m.status).font(.callout).foregroundStyle(.secondary)
                Spacer()
            }
            if let p = m.progress { ProgressView(value: p) }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear { m.refresh() }
        .confirmationDialog("Delete \(confirmDelete?.pretty ?? "")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { p in
            Button("Delete", role: .destructive) { m.delete(p) }
        } message: { p in
            Text("This removes the print from the sensor itself, so it also stops working in Ubuntu (and for sudo).\n\(p.uid)")
        }
    }
}

@main struct SudoWoodoApp: App {
    var body: some Scene {
        WindowGroup("SudoWoodo") { ContentView() }.windowResizability(.contentSize)
    }
}
