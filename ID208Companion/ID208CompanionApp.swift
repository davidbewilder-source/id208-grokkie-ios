import SwiftUI
import UIKit
import CoreBluetooth
import UserNotifications

@main
struct ID208CompanionApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .environmentObject(WatchBLEManager.shared)
                .environmentObject(NotesStore.shared)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Touch the singleton so the restoring CBCentralManager exists as early as possible.
        _ = WatchBLEManager.shared
        _ = BackgroundVoiceUploader.shared
        // Ask for notification permission so Grokkie replies can reach the watch like WhatsApp (ANCS).
        ReplyNotifier.shared.configure()
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        WatchBLEManager.shared.refreshNotificationStatus()
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundVoiceUploader.shared.backgroundCompletionHandler = completionHandler
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            WatchTab()
                .tabItem { Label("Grokkie", systemImage: "applewatch") }
            NotesTab()
                .tabItem { Label("Work Notes", systemImage: "note.text") }
            BotsTab()
                .tabItem { Label("Bots", systemImage: "chart.line.uptrend.xyaxis") }
            MediaLogTab()
                .tabItem { Label("Media & Log", systemImage: "music.note.list") }
        }
        .tint(.teal)
    }
}

// MARK: - shared bits

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.11))
        .cornerRadius(14)
    }
}

func timeString(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "MMM d, h:mm:ss a"
    return f.string(from: d)
}

// MARK: - Tab 1: Watch / Grokkie

struct WatchTab: View {
    @EnvironmentObject var ble: WatchBLEManager
    @State private var testMessage = "Hello from Grokkie"
    @State private var serverBase = WatchAPI.shared.base
    @State private var showPicker = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    Card(title: "Connection") {
                        HStack {
                            Circle().fill(ble.isConnected ? Color.green : (ble.isScanning ? Color.yellow : Color.orange))
                                .frame(width: 12, height: 12)
                            Text(ble.stateLabel).font(.title3.bold())
                        }
                        if !ble.deviceName.isEmpty { Text(ble.deviceName).foregroundColor(.secondary) }
                        if !ble.batteryText.isEmpty { Text("Battery: \(ble.batteryText)") }
                        if !ble.deviceInfoText.isEmpty { Text(ble.deviceInfoText).font(.footnote).foregroundColor(.secondary) }
                        HStack {
                            Button(ble.isScanning ? "Stop scan" : "Connect / Scan") {
                                if ble.isScanning { ble.stopScan() } else { ble.startScan(); showPicker = true }
                            }.buttonStyle(.borderedProminent)
                            Button("Bind (legacy)") { ble.bindLegacy() }
                                .buttonStyle(.bordered).disabled(!ble.isConnected)
                        }
                        HStack {
                            Button("Forget watch") { ble.forgetAndRescan() }.buttonStyle(.bordered)
                            if ble.backgroundReady {
                                Label("Background ready", systemImage: "moon.zzz.fill").font(.footnote).foregroundColor(.teal)
                            }
                        }
                        if showPicker || !ble.discovered.isEmpty {
                            ForEach(ble.discovered, id: \.identifier) { p in
                                Button {
                                    ble.connect(p); showPicker = false
                                } label: {
                                    HStack {
                                        Image(systemName: "applewatch")
                                        Text(p.name ?? "Unknown")
                                        Spacer()
                                        Text(String(p.identifier.uuidString.prefix(8))).font(.caption).foregroundColor(.secondary)
                                    }
                                }.buttonStyle(.bordered)
                            }
                            if ble.discovered.isEmpty && ble.isScanning {
                                Text("Looking for ID208 Plus...").font(.footnote).foregroundColor(.secondary)
                            }
                        }
                    }

                    Card(title: "Voice Mode") {
                        Picker("Voice mode", selection: $ble.voiceMode) {
                            ForEach(VoiceMode.allCases) { m in Text(m.label).tag(m) }
                        }.pickerStyle(.segmented)
                        Text("Press the Alexa button on the watch and talk. Works while this app is in the background or the phone is locked.")
                            .font(.footnote).foregroundColor(.secondary)
                        if ble.streaming {
                            Label("Receiving voice... \(ble.streamBytes) bytes", systemImage: "waveform").foregroundColor(.teal)
                        }
                        if !ble.lastVoiceStatus.isEmpty {
                            Text("Last: \(ble.lastVoiceStatus)").font(.footnote)
                        }
                    }

                    Card(title: "Reply Delivery") {
                        Toggle("ANCS notification (WhatsApp-style)", isOn: $ble.ancsReplies)
                        Text("On: replies are posted as an iPhone notification titled Grokkie, which the watch shows in full across 2-3 lines like WhatsApp. Allow notifications when iOS asks, and keep Grokkie Watch notifications on in the watch's notification settings.")
                            .font(.footnote).foregroundColor(.secondary)
                        if !ble.notificationStatus.isEmpty {
                            Text(ble.notificationStatus).font(.footnote)
                                .foregroundColor(ble.notificationStatus == "Notifications allowed" ? .green : .orange)
                        }
                        Toggle("Silent on iPhone (watch still alerts)", isOn: $ble.silentOnPhone)
                        Text("On: Grokkie reply and test notifications make no sound on the iPhone. They still appear and are forwarded to the watch, which shows and vibrates for them.")
                            .font(.footnote).foregroundColor(.secondary)
                        Toggle("Also send BLE backup pages", isOn: $ble.bleBackupWithNotification)
                            .disabled(!ble.ancsReplies)
                        Text("If notifications are off, replies fall back to Bluetooth as short pages of up to 20 characters, which the watch does display.")
                            .font(.footnote).foregroundColor(.secondary)
                        Button("Send test notification") { ble.sendTestNotification() }
                            .buttonStyle(.bordered)
                        Button("Enable Watch ANCS (Other)") { ble.enableWatchANCS(manual: true) }
                            .buttonStyle(.bordered)
                            .disabled(!ble.isConnected)
                        Text("Turns on the watch's notification master switch and the \"Other\" app switch (where Grokkie Watch notifications land) and opens ANCS. This runs automatically every time the watch connects; tap it to resend. The watch's replies show in Media & Log.")
                            .font(.footnote).foregroundColor(.secondary)
                        if !ble.ancsStatus.isEmpty {
                            Text(ble.ancsStatus).font(.footnote).foregroundColor(.secondary)
                        }
                    }

                    Card(title: "P&L Watch Face (ID208 Plus)") {
                        Text("Updates custom1.iwf with live APEX + Poly P&L (320×385 dark dashboard, bottom-left clock preserved).")
                            .font(.footnote).foregroundColor(.secondary)
                        Button(ble.faceSyncBusy ? "Uploading P&L Face..." : "Push P&L Watch Face Now") {
                            ble.pushPnLWatchFace(manual: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!ble.isConnected || ble.faceSyncBusy || ble.streaming)
                        if ble.faceSyncBusy {
                            ProgressView(value: ble.faceSyncProgress)
                        }
                        if !ble.faceSyncStatus.isEmpty {
                            Text(ble.faceSyncStatus).font(.footnote)
                                .foregroundColor(ble.faceSyncStatus.hasPrefix("Failed") ? .orange : .teal)
                        }
                        if let t = ble.lastFaceSyncAt {
                            Text("Last face update: \(timeString(t))").font(.caption).foregroundColor(.secondary)
                        }
                        Toggle("Hourly Watch-Face Sync", isOn: $ble.hourlyFaceSync)
                        Text("Automatically refreshes custom1.iwf every hour while connected (auto-enables after your first successful push).")
                            .font(.caption).foregroundColor(.secondary)
                        Divider()
                        Button(ble.dialProbeBusy ? "Probing..." : "Probe Watch Faces (Read-Only)") {
                            ble.probeWatchFaces()
                        }
                        .buttonStyle(.bordered)
                        .disabled(!ble.isConnected || ble.dialProbeBusy || ble.faceSyncBusy)
                        if !ble.dialProbeStatus.isEmpty {
                            Text(ble.dialProbeStatus).font(.footnote)
                        }
                        if !ble.dialProbeSummary.isEmpty {
                            Text(ble.dialProbeSummary)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }

                    Card(title: "Send to Watch") {
                        TextField("Message", text: $testMessage).textFieldStyle(.roundedBorder)
                        Button("Send") { ble.sendText(testMessage) }
                            .buttonStyle(.borderedProminent).disabled(!ble.isConnected || testMessage.isEmpty)
                    }

                    Card(title: "Voice Transcript & Reply Log") {
                        if ble.voiceLog.isEmpty {
                            Text("No voice messages yet.").foregroundColor(.secondary)
                        }
                        ForEach(ble.voiceLog) { v in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(timeString(v.time)) · \(v.mode) · \(v.bytes) B").font(.caption).foregroundColor(.secondary)
                                if !v.transcript.isEmpty { Text("You: \(v.transcript)") }
                                if !v.reply.isEmpty { Text("Reply: \(v.reply)").foregroundColor(.teal) }
                                Text(v.status).font(.caption2).foregroundColor(v.status == "ok" ? .green : .orange)
                            }
                            Divider()
                        }
                        if !ble.voiceLog.isEmpty {
                            Button("Clear voice log") { ble.clearVoiceLog() }.font(.footnote)
                        }
                    }

                    Card(title: "Server") {
                        TextField("Server base URL", text: $serverBase)
                            .textFieldStyle(.roundedBorder)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .keyboardType(.URL)
                        Button("Save server URL") { WatchAPI.shared.base = serverBase; serverBase = WatchAPI.shared.base }
                            .buttonStyle(.bordered)
                    }
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("ID208 · Grokkie")
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Tab 2: Work Notes

struct NotesTab: View {
    @EnvironmentObject var notes: NotesStore
    @State private var draft = ""
    @State private var tags = ""
    @State private var filter = ""

    var filtered: [WorkNote] {
        let all = notes.sorted
        guard !filter.isEmpty else { return all }
        return all.filter { $0.text.localizedCaseInsensitiveContains(filter) || $0.tags.joined(separator: " ").localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 10) {
                VStack(spacing: 8) {
                    TextEditor(text: $draft)
                        .frame(minHeight: 70, maxHeight: 110)
                        .padding(6)
                        .background(Color(white: 0.13))
                        .cornerRadius(10)
                    HStack {
                        TextField("tags, comma separated", text: $tags).textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let t = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                            notes.add(draft, tags: t)
                            draft = ""; tags = ""
                        }.buttonStyle(.borderedProminent).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    HStack {
                        Button {
                            Task { await notes.sync() }
                        } label: { Label("Sync with PC", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                        Text("\(notes.notes.count) note(s)").font(.footnote).foregroundColor(.secondary)
                    }
                    if !notes.status.isEmpty { Text(notes.status).font(.footnote).foregroundColor(.secondary) }
                    TextField("Filter", text: $filter).textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal)

                List {
                    ForEach(filtered) { n in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(n.text)
                            HStack {
                                Text(n.t.replacingOccurrences(of: "T", with: " "))
                                if !n.tags.isEmpty { Text(n.tags.map { "#" + $0 }.joined(separator: " ")) }
                                Text(n.source)
                            }.font(.caption).foregroundColor(.secondary)
                        }
                    }
                    .onDelete { idx in
                        let ids = Set(idx.map { filtered[$0].id })
                        notes.delete(ids)
                    }
                }
                .listStyle(.plain)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Work Notes")
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Tab 3: Bots

struct BotsTab: View {
    @EnvironmentObject var ble: WatchBLEManager
    @State private var status: BotStatus?
    @State private var error = ""
    @State private var loading = false
    @State private var updated: Date?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    Card(title: "APEX") {
                        if let a = status?.apex {
                            row("State", a.state); row("Mode", a.mode)
                            if let t = a.trades { row("Trades", "\(t)") }
                            if let p = a.net_pnl { row("Net PnL", String(format: "%.2f", p)) }
                            if let b = a.active_bots { row("Active bots", "\(b)") }
                        } else { Text("—").foregroundColor(.secondary) }
                    }
                    Card(title: "Sniper") {
                        if let s = status?.sniper {
                            row("State", s.state); row("Mode", s.mode)
                            if let o = s.open_positions { row("Open positions", "\(o)") }
                            if let b = s.enabled_books { row("Books", b.joined(separator: ", ")) }
                        } else { Text("—").foregroundColor(.secondary) }
                    }
                    Card(title: "2x or Die") {
                        if let x = status?.twox {
                            row("State", x.state)
                            if let r = x.record {
                                row("Record", "\(r.W ?? 0)-\(r.L ?? 0)")
                                if let u = r.units { row("Units", String(format: "%.2f", u)) }
                                if let roi = r.roi_pct { row("ROI", String(format: "%.2f%%", roi)) }
                            }
                        } else { Text("—").foregroundColor(.secondary) }
                    }
                    if let s = status?.short { Card(title: "Summary") { Text(s).font(.footnote) } }
                    if !error.isEmpty { Text(error).foregroundColor(.orange).font(.footnote) }
                    HStack {
                        Button(loading ? "Refreshing..." : "Refresh") { Task { await refresh() } }.buttonStyle(.bordered)
                        Button("Push to Watch") {
                            if let s = status?.short ?? summaryFallback() { ble.sendText("Bots: " + s) }
                        }.buttonStyle(.borderedProminent).disabled(!ble.isConnected || status == nil)
                    }
                    Card(title: "Watch Weather Screen") {
                        Text("Shows live bot P&L on the watch's Weather screen. Label: A = APEX equity + today's P&L, P = Polymarket paper P&L today. Big number: APEX equity. High/low: today's equity range. Icon: sunny up, cloudy flat, rain down. 3-day row: previous 3 trading days (high = closing equity, low = day P&L in cents). Syncs on connect and every 5 min.")
                            .font(.footnote).foregroundColor(.secondary)
                        Button(ble.pnlWeatherBusy ? "Syncing..." : "Sync Bot P&L") { ble.syncPnLWeather(manual: true) }
                            .buttonStyle(.borderedProminent).disabled(!ble.isConnected || ble.pnlWeatherBusy)
                        if !ble.pnlWeatherStatus.isEmpty {
                            Text(ble.pnlWeatherStatus).font(.footnote)
                        }
                    }
                    if let u = updated { Text("Updated \(timeString(u))").font(.caption).foregroundColor(.secondary) }
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Bots")
            .refreshable { await refresh() }
            .onAppear { Task { await refresh() } }
        }
        .navigationViewStyle(.stack)
    }

    func row(_ k: String, _ v: String?) -> some View {
        HStack { Text(k).foregroundColor(.secondary); Spacer(); Text(v ?? "—") }.font(.subheadline)
    }

    func summaryFallback() -> String? { status == nil ? nil : "status" }

    @MainActor
    func refresh() async {
        loading = true
        defer { loading = false }
        do {
            status = try await WatchAPI.shared.botStatus()
            updated = Date()
            error = ""
        } catch {
            self.error = "Can't reach KOHLSPC (\(error.localizedDescription)). Is Tailscale on?"
        }
    }
}

// MARK: - Tab 4: Media & Log

struct MediaLogTab: View {
    @EnvironmentObject var ble: WatchBLEManager
    @State private var query = ""
    @State private var mediaStatus = ""
    @State private var nowPlaying = ""

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Card(title: "YouTube Music (on KOHLSPC)") {
                    HStack {
                        mediaButton("backward.fill", "prev")
                        mediaButton("playpause.fill", "play_pause")
                        mediaButton("forward.fill", "next")
                        mediaButton("speaker.minus.fill", "vol_down")
                        mediaButton("speaker.plus.fill", "vol_up")
                    }
                    HStack {
                        TextField("Search YouTube Music", text: $query).textFieldStyle(.roundedBorder)
                        Button("Play") {
                            Task {
                                do { let r = try await WatchAPI.shared.youtubeMusic(query); mediaStatus = (r.ok ?? false) ? "Opened: \(r.url ?? query)" : "Failed: \(r.error ?? "")" }
                                catch { mediaStatus = "Failed: \(error.localizedDescription)" }
                            }
                        }.buttonStyle(.bordered).disabled(query.isEmpty)
                    }
                    HStack {
                        Button("Now playing") {
                            Task {
                                do { let n = try await WatchAPI.shared.nowPlaying(); nowPlaying = (n.ok ?? false) ? [n.title, n.artist].compactMap { $0 }.joined(separator: " - ") : (n.detail ?? "Nothing found") }
                                catch { nowPlaying = "Failed: \(error.localizedDescription)" }
                            }
                        }.buttonStyle(.bordered)
                        Button("Push title to watch") { if !nowPlaying.isEmpty { ble.sendText(nowPlaying) } }
                            .buttonStyle(.bordered).disabled(!ble.isConnected || nowPlaying.isEmpty)
                    }
                    if !nowPlaying.isEmpty { Text(nowPlaying).font(.footnote) }
                    if !mediaStatus.isEmpty { Text(mediaStatus).font(.footnote).foregroundColor(.secondary) }
                }
                .padding(.horizontal)

                HStack {
                    Text("Packet Log").font(.headline)
                    Spacer()
                    Button("Copy") { UIPasteboard.general.string = ble.packetLogText }
                    Button("Clear") { ble.clearLog() }
                }
                .padding(.horizontal)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(ble.packetLog) { e in
                                Text("\(logTime(e.time)) \(e.direction) \(e.text)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(color(e.direction))
                                    .id(e.id)
                            }
                        }
                        .padding(.horizontal)
                    }
                    .onChange(of: ble.packetLog.count) { _ in
                        if let last = ble.packetLog.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            .padding(.top, 8)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Media & Log")
        }
        .navigationViewStyle(.stack)
    }

    func mediaButton(_ icon: String, _ action: String) -> some View {
        Button {
            Task {
                do {
                    let r = try await WatchAPI.shared.mediaControl(action)
                    mediaStatus = (r.ok ?? false) ? "Sent \(action)" : "Failed: \(r.error ?? "")"
                    if let n = r.now_playing, n.ok ?? false { nowPlaying = [n.title, n.artist].compactMap { $0 }.joined(separator: " - ") }
                } catch { mediaStatus = "Failed: \(error.localizedDescription)" }
            }
        } label: {
            Image(systemName: icon).frame(maxWidth: .infinity)
        }.buttonStyle(.bordered)
    }

    func logTime(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: d)
    }

    func color(_ dir: String) -> Color {
        switch dir {
        case "TX": return .teal
        case "RX": return .white
        case "ERR": return .red
        default: return .gray
        }
    }
}
