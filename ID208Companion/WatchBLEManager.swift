import Foundation
import CoreBluetooth
import UIKit
import Combine

struct PacketLogEntry: Identifiable, Equatable {
    let id = UUID()
    let time: Date
    let direction: String   // RX / TX / INFO / ERR
    let text: String
}

struct VoiceLogEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var time: Date
    var mode: String
    var bytes: Int
    var transcript: String
    var action: String
    var reply: String
    var status: String
}

enum VoiceMode: String, CaseIterable, Identifiable, Codable {
    case auto, note, grokkie
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Auto"
        case .note: return "Always Work Note"
        case .grokkie: return "Grokkie"
        }
    }
}

/// CoreBluetooth central with state restoration so iOS relaunches / wakes the app in the
/// background whenever the ID208 Plus sends a notification (e.g. the Alexa button).
final class WatchBLEManager: NSObject, ObservableObject {
    static let shared = WatchBLEManager()

    static let restoreIdentifier = "com.kohl.id208companion.central"
    private static let savedPeripheralKey = "id208.savedPeripheralUUID"
    private static let voiceModeKey = "id208.voiceMode"
    private static let voiceLogKey = "id208.voiceLog"

    @Published private(set) var stateLabel = "Starting"
    @Published private(set) var isConnected = false
    @Published private(set) var isScanning = false
    @Published private(set) var backgroundReady = false
    @Published private(set) var deviceName = ""
    @Published private(set) var batteryText = ""
    @Published private(set) var deviceInfoText = ""
    @Published private(set) var discovered: [CBPeripheral] = []
    @Published private(set) var packetLog: [PacketLogEntry] = []
    @Published private(set) var voiceLog: [VoiceLogEntry] = []
    @Published private(set) var lastVoiceStatus = ""
    @Published private(set) var streaming = false
    @Published private(set) var streamBytes = 0
    @Published var voiceMode: VoiceMode = .auto {
        didSet { UserDefaults.standard.set(voiceMode.rawValue, forKey: Self.voiceModeKey) }
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var savedUUID: UUID?

    // write queue (serialised, paced)
    private var txQueue: [Data] = []
    private var txBusy = false
    /// Recent writes (time, type, bytes, head) so a delayed didWriteValueFor error names the packet that failed.
    private var recentWrites: [(time: Date, type: String, len: Int, head: String)] = []
    private var writePropsLogged = false

    // voice stream state
    private var voiceBuffer = Data()
    private var streamActive = false
    private var endHandled = false
    private var lastSeq: Int? = nil

    // bind helper
    private var bindPending = false
    private var v3Seq: UInt16 = 0
    private var v3RxBuffer: [UInt8] = []
    private var v3RxExpected = 0

    private override init() {
        super.init()
        if let s = UserDefaults.standard.string(forKey: Self.savedPeripheralKey) { savedUUID = UUID(uuidString: s) }
        if let m = UserDefaults.standard.string(forKey: Self.voiceModeKey), let vm = VoiceMode(rawValue: m) { voiceMode = vm }
        if let d = UserDefaults.standard.data(forKey: Self.voiceLogKey),
           let v = try? JSONDecoder().decode([VoiceLogEntry].self, from: d) { voiceLog = v }
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    // MARK: logging

    func log(_ direction: String, _ text: String) {
        let e = PacketLogEntry(time: Date(), direction: direction, text: text)
        packetLog.append(e)
        if packetLog.count > 1500 { packetLog.removeFirst(packetLog.count - 1500) }
    }

    func clearLog() { packetLog.removeAll() }

    var packetLogText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return packetLog.map { "\(f.string(from: $0.time))  \($0.direction)  \($0.text)" }.joined(separator: "\n")
    }

    // MARK: connection control

    func startScan() {
        guard central.state == .poweredOn else { log("ERR", "Bluetooth not powered on"); return }
        discovered.removeAll()
        isScanning = true
        stateLabel = "Scanning"
        // Unfiltered scan so the watch shows up even if it doesn't advertise 0AF0.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        log("INFO", "Scanning for watches...")
    }

    func stopScan() {
        if central.isScanning { central.stopScan() }
        isScanning = false
    }

    func connect(_ p: CBPeripheral) {
        stopScan()
        peripheral = p
        p.delegate = self
        savedUUID = p.identifier
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedPeripheralKey)
        deviceName = p.name ?? "ID208 Plus"
        stateLabel = "Connecting"
        log("INFO", "Connecting to \(p.name ?? p.identifier.uuidString)")
        central.connect(p, options: nil)
    }

    func disconnect() {
        savedUUID = nil
        UserDefaults.standard.removeObject(forKey: Self.savedPeripheralKey)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        stateLabel = "Disconnected"
    }

    func forgetAndRescan() {
        disconnect()
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        startScan()
    }

    /// Legacy bind (04 01 ...) for when the watch sits on the binding screen.
    func bindLegacy() {
        guard isConnected else { log("ERR", "Not connected"); return }
        bindPending = true
        log("INFO", "Bind (legacy): sending 04 01")
        enqueue(Data(ID208Protocol.bindStart))
    }

    private func reconnectSaved() {
        guard central.state == .poweredOn, let uuid = savedUUID else { return }
        if let p = peripheral, p.identifier == uuid, p.state == .connected || p.state == .connecting { return }
        let known = central.retrievePeripherals(withIdentifiers: [uuid])
        if let p = known.first {
            peripheral = p
            p.delegate = self
            deviceName = p.name ?? "ID208 Plus"
            if p.state == .connected {
                isConnected = true
                p.discoverServices(nil)
            } else {
                stateLabel = "Waiting for watch"
                // Pending connection: never times out; iOS connects whenever the watch is in range,
                // even if the app is suspended.
                central.connect(p, options: nil)
                log("INFO", "Queued reconnect to saved watch \(p.name ?? uuid.uuidString)")
            }
        } else {
            log("INFO", "Saved watch not known to iOS yet; scanning")
            startScan()
        }
    }

    private func refreshState() {
        if central.state != .poweredOn {
            switch central.state {
            case .poweredOff: stateLabel = "Bluetooth off"
            case .unauthorized: stateLabel = "Bluetooth permission denied"
            case .unsupported: stateLabel = "Bluetooth unsupported"
            default: stateLabel = "Bluetooth unavailable"
            }
            backgroundReady = false
            return
        }
        if isConnected {
            stateLabel = backgroundReady ? "Connected · Background Ready" : "Connected"
        } else if isScanning {
            stateLabel = "Scanning"
        } else if savedUUID != nil {
            stateLabel = "Waiting for watch (auto-reconnect)"
        } else {
            stateLabel = "Not connected"
        }
    }

    // MARK: writes

    func enqueue(_ d: Data) {
        txQueue.append(d)
        pumpTx()
    }

    func enqueue(_ chunks: [Data]) {
        txQueue.append(contentsOf: chunks)
        pumpTx()
    }

    // MARK: enable watch ANCS + "Other" notifications (VeryFit deleted, so no in-app toggle)

    @Published private(set) var ancsStatus = ""

    /// Turn on the watch's notification-centre master switch, all per-app switches including
    /// "Other" (where our sideloaded app's iPhone notifications land), and open ANCS, then read
    /// the switches back. Replies (03 30 / 06 30 / 02 10) are logged in Media & Log.
    func enableWatchANCS(manual: Bool = false) {
        guard isConnected else {
            if manual { ancsStatus = "Watch not connected" }
            return
        }
        let seq = ID208Protocol.enableANCSOtherSequence()
        log("INFO", "Enable watch ANCS (Other)\(manual ? " (manual)" : " (on connect)"): " +
            seq.map { ID208Protocol.hex($0) }.joined(separator: " | "))
        for p in seq { enqueue(Data(p)) }
        ancsStatus = "Sent\(manual ? "" : " on connect") \(Self.hhmm.string(from: Date())); watch replies appear in Media & Log"
    }

    private static let hhmm: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f
    }()

    // MARK: replies -> watch (iOS notification / ANCS first, safe BLE fallback)

    private static let ancsBLEBackupKey = "id208.ancsBleBackup"
    /// Deliver replies as an iOS local notification (forwarded to the watch like WhatsApp). Default on.
    @Published var ancsReplies: Bool = ReplyNotifier.ancsEnabled {
        didSet { UserDefaults.standard.set(ancsReplies, forKey: ReplyNotifier.ancsKey) }
    }
    /// Also send the BLE 05 03 alert (short pages) when the iOS notification was posted. Default off.
    @Published var bleBackupWithNotification: Bool = UserDefaults.standard.bool(forKey: WatchBLEManager.ancsBLEBackupKey) {
        didSet { UserDefaults.standard.set(bleBackupWithNotification, forKey: WatchBLEManager.ancsBLEBackupKey) }
    }
    /// Grokkie notifications silent on the iPhone (no sound); the watch still shows and vibrates. Default on.
    @Published var silentOnPhone: Bool = ReplyNotifier.silentOnPhone {
        didSet { UserDefaults.standard.set(silentOnPhone, forKey: ReplyNotifier.silentKey) }
    }
    @Published private(set) var notificationStatus = ""

    /// Same reply text posted again within this window is treated as a duplicate and not posted again.
    static let duplicateReplyWindow: TimeInterval = 5
    private var lastPostedReply = ""
    private var lastPostedReplyAt = Date.distantPast

    func refreshNotificationStatus() {
        ReplyNotifier.shared.authorizationStatus { [weak self] st in
            switch st {
            case .authorized, .provisional, .ephemeral: self?.notificationStatus = "Notifications allowed"
            case .denied: self?.notificationStatus = "Notifications OFF: enable them in iOS Settings > Grokkie Watch > Notifications"
            default: self?.notificationStatus = "Notification permission not decided yet"
            }
        }
    }

    /// Pages waiting to go to the watch over BLE, shown one short legacy notification at a time.
    private var pageQueue: [String] = []
    private var pagePumpRunning = false
    /// Seconds each BLE page stays on the watch before the next page replaces it.
    static let pageDwellSeconds: Double = 5

    /// Show a reply on the watch.
    /// 1. If "ANCS notification" is on and iOS notifications are allowed, post a local notification
    ///    titled "Grokkie" with the full reply; iOS forwards it to the watch exactly like WhatsApp,
    ///    so the whole text shows across 2-3 lines.
    /// 2. BLE fallback: the legacy 05 03 alert only displayed short text (17 characters showed, a
    ///    69-character reply never appeared), so the fallback sends <= 20-character pages, which are
    ///    known to display, instead of one long alert that the watch silently drops.
    func sendText(_ message: String) {
        let clean = message.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !clean.isEmpty else { return }
        if clean == lastPostedReply && Date().timeIntervalSince(lastPostedReplyAt) < Self.duplicateReplyWindow {
            log("INFO", String(format: "Duplicate reply suppressed (same text posted %.1f s ago): %@",
                               Date().timeIntervalSince(lastPostedReplyAt), clean))
            return
        }
        lastPostedReply = clean
        lastPostedReplyAt = Date()
        guard ancsReplies else {
            sendBLEPages(clean, reason: "ANCS notification off")
            return
        }
        ReplyNotifier.shared.authorizationStatus { [weak self] st in
            guard let self = self else { return }
            switch st {
            case .authorized, .provisional, .ephemeral:
                ReplyNotifier.shared.post(body: clean) { ok in
                    if ok {
                        self.log("INFO", "Reply posted as iOS notification (ANCS -> watch): \(clean)")
                        if self.bleBackupWithNotification { self.sendBLEPages(clean, reason: "BLE backup") }
                    } else {
                        self.sendBLEPages(clean, reason: "iOS notification failed")
                    }
                }
            default:
                self.sendBLEPages(clean, reason: "iOS notifications not allowed")
            }
        }
    }

    /// Post a test notification so Kohl can check that Grokkie Watch notifications reach the watch.
    func sendTestNotification() {
        ReplyNotifier.shared.post(body: "Test from Grokkie: this is a longer reply that should wrap across two or three lines on the watch, like WhatsApp.") { [weak self] ok in
            self?.log("INFO", ok ? "Test notification posted" : "Test notification FAILED (notifications not allowed?)")
            self?.refreshNotificationStatus()
        }
    }

    private func sendBLEPages(_ message: String, reason: String) {
        let pages = ID208Protocol.watchPages(message)
        guard !pages.isEmpty else { return }
        log("INFO", "BLE fallback (\(reason)): \(message) (\(pages.count) page(s) of <= 20 chars)")
        pageQueue.append(contentsOf: pages)
        pumpPages()
    }

    private func pumpPages() {
        guard !pagePumpRunning else { return }
        pagePumpRunning = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            while !self.pageQueue.isEmpty {
                let page = self.pageQueue.removeFirst()
                let chunks = ID208Protocol.watchTextChunks(page)
                self.log("INFO", "Watch page: \(page) (\(chunks.count) chunk(s))")
                self.enqueue(chunks)
                if !self.pageQueue.isEmpty {
                    try? await Task.sleep(nanoseconds: UInt64(Self.pageDwellSeconds * 1_000_000_000))
                }
            }
            self.pagePumpRunning = false
        }
    }

    private func pumpTx() {
        guard !txBusy, !txQueue.isEmpty, let p = peripheral, let c = writeChar, p.state == .connected else { return }
        let d = txQueue.removeFirst()
        let type: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
        txBusy = true
        p.writeValue(d, for: c, type: type)
        let b = [UInt8](d)
        recentWrites.append((Date(), type == .withResponse ? "withResponse" : "withoutResponse", d.count,
                             ID208Protocol.hex(Array(b.prefix(10)))))
        if recentWrites.count > 12 { recentWrites.removeFirst(recentWrites.count - 12) }
        log("TX", "[0AF6] " + ID208Protocol.hex(d))
        let delay = type == .withResponse ? 0.03 : 0.12
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self else { return }
            self.txBusy = false
            self.pumpTx()
        }
    }

    /// Log 0AF6 properties and both write limits (withResponse can be 512 = Long Write; withoutResponse = ATT MTU - 3).
    private func logWriteLimits(_ p: CBPeripheral, _ c: CBCharacteristic, when: String) {
        let pr = c.properties
        var names: [String] = []
        if pr.contains(.write) { names.append("write") }
        if pr.contains(.writeWithoutResponse) { names.append("writeWithoutResponse") }
        if pr.contains(.notify) { names.append("notify") }
        if pr.contains(.indicate) { names.append("indicate") }
        if pr.contains(.read) { names.append("read") }
        let wr = p.maximumWriteValueLength(for: .withResponse)
        let nr = p.maximumWriteValueLength(for: .withoutResponse)
        let type = pr.contains(.write) ? "withResponse" : "withoutResponse"
        log("INFO", "0AF6 \(when): properties [\(names.joined(separator: ", "))] raw 0x\(String(pr.rawValue, radix: 16)); " +
            "max write withResponse \(wr), withoutResponse \(nr) (ATT MTU - 3); writes use \(type); " +
            "V3 chunk limit \(ID208Protocol.v3WriteChunkLimit(withoutResponseMax: nr))")
        writePropsLogged = true
    }

    // MARK: bot P&L -> watch Weather screen

    @Published private(set) var pnlWeatherStatus = ""
    @Published private(set) var pnlWeatherBusy = false
    /// Minutes between automatic Weather-screen P&L refreshes while the watch is connected.
    static let pnlWeatherIntervalMinutes: Double = 5
    private var pnlWeatherTimer: Timer?
    private var pnlWeatherInFlight = false

    /// Fetch live bot P&L from KOHLSPC and write it to the watch's Weather screen:
    /// weather switch on (03 2D AA), forecast/today data (0A 01), city label (0A 02).
    func syncPnLWeather(manual: Bool = false, refresh: Bool = false) {
        guard isConnected, writeChar != nil else {
            if manual { pnlWeatherStatus = "Watch not connected" }
            return
        }
        guard !pnlWeatherInFlight else { return }
        pnlWeatherInFlight = true
        pnlWeatherBusy = true
        if manual { pnlWeatherStatus = "Fetching bot P&L..." }
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let w = try await WatchAPI.shared.fetchPnLWeather(refresh: refresh || manual)
                await MainActor.run {
                    guard self.isConnected else {
                        self.pnlWeatherInFlight = false
                        self.pnlWeatherBusy = false
                        return
                    }
                    let days = (w.future ?? []).map {
                        ID208Protocol.WeatherDay(type: $0.weather_code ?? 0, maxTemp: $0.max_temp ?? 0, minTemp: $0.min_temp ?? 0)
                    }
                    // Weather push switch on (03 2D AA).
                    self.enqueue(Data(ID208Protocol.weatherSwitchOn))
                    // V3 weather (framed cmd 0x003A): the format newer IDO firmware such as the ID208 Plus uses.
                    self.v3Seq &+= 1
                    let frame = ID208Protocol.weatherV3Frame(
                        city: w.city, type: w.weather_code, current: w.current_temp, max: w.max_temp, min: w.min_temp,
                        future: days, seq: self.v3Seq)
                    if let pp = self.peripheral, let cc = self.writeChar, !self.writePropsLogged {
                        self.logWriteLimits(pp, cc, when: "before weather sync")
                    }
                    // Never size chunks from maximumWriteValueLength(.withResponse) (512 = Long Write, rejected by 0AF6).
                    let noResp = self.peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
                    let withResp = self.peripheral?.maximumWriteValueLength(for: .withResponse) ?? 0
                    let maxLen = ID208Protocol.v3WriteChunkLimit(withoutResponseMax: noResp)
                    let pieces = ID208Protocol.splitV3Frame(frame, maxLen: maxLen)
                    self.log("INFO", "Weather V3 frame \(frame.count) bytes -> \(pieces.count) write(s), chunk limit \(maxLen) " +
                        "(max withoutResponse \(noResp), withResponse \(withResp)); pieces " +
                        pieces.map { "\($0.count)B" }.joined(separator: "+") +
                        "; continuations start with 0x33")
                    self.enqueue(pieces)
                    // Legacy weather (0A 01 data + 0A 02 city), kept for older firmware; ignored if unsupported.
                    let forecast = ID208Protocol.weatherForecastPacket(
                        todayType: w.weather_code, current: w.current_temp, max: w.max_temp, min: w.min_temp,
                        humidity: w.humidity ?? 0, uv: w.uv ?? 0, aqi: w.aqi ?? 0, future: days)
                    self.enqueue(forecast)
                    self.enqueue(ID208Protocol.weatherCityPacket(w.city))
                    let f = DateFormatter()
                    f.dateFormat = "h:mm a"
                    self.pnlWeatherStatus = "Sent \(f.string(from: Date())): " + w.summary
                    self.log("INFO", "Weather P&L sync\(manual ? " (manual)" : ""): \(w.summary)")
                    self.pnlWeatherInFlight = false
                    self.pnlWeatherBusy = false
                }
            } catch {
                await MainActor.run {
                    self.pnlWeatherStatus = "P&L sync failed: \(error.localizedDescription)"
                    self.log("ERR", "Weather P&L sync failed: \(error.localizedDescription)")
                    self.pnlWeatherInFlight = false
                    self.pnlWeatherBusy = false
                }
            }
        }
    }

    private func startPnLWeatherTimer() {
        pnlWeatherTimer?.invalidate()
        let t = Timer(timeInterval: Self.pnlWeatherIntervalMinutes * 60, repeats: true) { [weak self] _ in
            self?.syncPnLWeather()
        }
        RunLoop.main.add(t, forMode: .common)
        pnlWeatherTimer = t
    }

    private func stopPnLWeatherTimer() {
        pnlWeatherTimer?.invalidate()
        pnlWeatherTimer = nil
    }

    // MARK: incoming frames

    /// Reassemble v3 replies (continuations start with 0x33) and log weather (0x3A) and function-table (0x1A) answers.
    private func noteV3Reply(_ b: [UInt8], channel: String) {
        var frame: [UInt8]? = nil
        if ID208Protocol.isV3(b) {
            let expected = b.count >= 8 ? (Int(b[6]) | (Int(b[7]) << 8)) + 3 : b.count
            if b.count >= expected {
                frame = Array(b.prefix(expected))
                v3RxBuffer = []
            } else {
                v3RxBuffer = b
                v3RxExpected = expected
            }
        } else if !v3RxBuffer.isEmpty && b.first == 0x33 {
            v3RxBuffer += b.dropFirst()
            if v3RxBuffer.count >= v3RxExpected {
                frame = Array(v3RxBuffer.prefix(v3RxExpected))
                v3RxBuffer = []
            }
        }
        guard let f = frame, f.count >= 10 else { return }
        let cmd = Int(f[8]) | (Int(f[9]) << 8)
        if cmd == 0x003A {
            log("INFO", "Weather V3 (33 3A) reply [\(channel)] " + ID208Protocol.hex(f))
        } else if cmd == 0x001A {
            log("INFO", "Function table (33 1A) reply [\(channel)] " + ID208Protocol.hex(f))
        }
    }

    private func handle(_ data: Data, channel: String) {
        let b = [UInt8](data)
        log("RX", "[\(channel)] " + ID208Protocol.hex(data))
        recordDialProbePacket(b, channel: channel)
        guard b.count >= 2 else { return }
        noteV3Reply(b, channel: channel)
        if b[0] == 0x0A || (b[0] == 0x03 && b[1] == 0x2D) || (b[0] == 0x02 && b[1] == 0xB1) {
            log("INFO", "Weather reply [\(channel)] " + ID208Protocol.hex(data))
        }
        // Notification-centre switch replies: 03 30 set ack, 02 10 status readback, 06 30 open ANCS.
        if (b[0] == 0x03 && b[1] == 0x30) || (b[0] == 0x02 && b[1] == 0x10) || (b[0] == 0x06 && b[1] == 0x30) {
            var note = "Notification switch reply [\(channel)] " + ID208Protocol.hex(data)
            if b[0] == 0x03 && b[1] == 0x30 && b.count >= 5 {
                // SET ack: 03 30 notify_switch status err (status 1 = success)
                note += b[3] == 0x01 ? " (ack: success)" : " (ack: status \(b[3]), err \(b[4]))"
            }
            if b[0] == 0x02 && b[1] == 0x10, let st = ID208Protocol.parseNoticeStatus(b) {
                note += " -> " + ID208Protocol.describeNoticeStatus(st)
            }
            log("INFO", note)
        }

        // 0. 0xD1 watch-face file transfer ACK
        if b[0] == 0xD1 && b.count >= 3 {
            handleD1Response(b)
            return
        }

                // 1. 07 40 ... watch event -> echo exact bytes
        if b[0] == 0x07 && b[1] == 0x40 {
            enqueue(data)
            return
        }

        // 2. 11 10 Alexa button -> 11 10 00 (Listening)
        if b[0] == 0x11 && b[1] == 0x10 {
            log("INFO", "Alexa button (11 10) -> replying 11 10 00")
            enqueue(Data(ID208Protocol.alexaAccept))
            return
        }

        // 3. 11 01 voice stream start
        if b[0] == 0x11 && b[1] == 0x01 {
            voiceBuffer = Data()
            streamActive = true
            endHandled = false
            lastSeq = nil
            streaming = true
            streamBytes = 0
            log("INFO", "Voice stream start")
            return
        }

        // 4. 11 02 <seq> <len_lo> <len_hi> <payload>
        if b[0] == 0x11 && b[1] == 0x02 {
            guard b.count > 5 else { return }
            if !streamActive { streamActive = true; endHandled = false; streaming = true }
            let seq = Int(b[2])
            if let ls = lastSeq, seq == ls { return } // duplicate notification
            lastSeq = seq
            let declared = Int(b[3]) | (Int(b[4]) << 8)
            var payload = Array(b[5...])
            if declared > 0 && declared < payload.count { payload = Array(payload.prefix(declared)) }
            voiceBuffer.append(contentsOf: payload)
            streamBytes = voiceBuffer.count
            return
        }

        // 5. 11 03 end of speech (watch repeats it; handle once per stream)
        if b[0] == 0x11 && b[1] == 0x03 {
            if endHandled { return }
            endHandled = true
            streamActive = false
            streaming = false
            enqueue(Data(ID208Protocol.voiceEndAck))
            let audio = voiceBuffer
            voiceBuffer = Data()
            log("INFO", "Voice stream end: \(audio.count) mSBC bytes, ACK 11 03 00 sent")
            uploadVoice(audio)
            return
        }

        if let bat = ID208Protocol.parseBattery(b) {
            batteryText = "\(bat.level)% (\(bat.voltageMV) mV)"
            return
        }
        if let info = ID208Protocol.parseDeviceInfo(b) {
            deviceInfoText = "ID \(info.deviceId) · FW \(info.firmware) · battery \(info.battery)% · " +
                (info.paired == 1 ? "bound" : "not bound (pair=\(info.paired))")
            if batteryText.isEmpty { batteryText = "\(info.battery)%" }
            return
        }
        if bindPending, let ch = ID208Protocol.parseBindChallenge(b) {
            bindPending = false
            let auth = ID208Protocol.bindAuth(challenge: ch.challenge, mac: ch.mac)
            log("INFO", "Bind challenge received; sending auth")
            enqueue(Data([0x03, 0x23, 0x02, 0x00]))
            enqueue(Data(auth))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.enqueue(Data(ID208Protocol.getDeviceInfo))
            }
            return
        }
        // 07 01 media buttons from the watch -> forward to PC media control
        if b[0] == 0x07 && b[1] == 0x01 && b.count >= 3 {
            let action: String?
            switch b[2] {
            case 0x01, 0x02: action = "play_pause"
            case 0x04: action = "prev"
            case 0x05: action = "next"
            default: action = nil
            }
            if let a = action {
                Task { _ = try? await WatchAPI.shared.mediaControl(a) }
            }
        }
    }

    // MARK: voice upload

    private func uploadVoice(_ audio: Data) {
        guard !audio.isEmpty else {
            lastVoiceStatus = "Empty voice stream"
            return
        }
        var bg: UIBackgroundTaskIdentifier = .invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: "id208.voiceUpload") {
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        }
        let mode = voiceMode
        lastVoiceStatus = "Uploading \(audio.count) bytes (\(mode.label))..."
        Task { [weak self] in
            guard let self = self else { return }
            var entry = VoiceLogEntry(time: Date(), mode: mode.label, bytes: audio.count, transcript: "", action: "", reply: "", status: "")
            do {
                let res = try await WatchAPI.shared.uploadVoiceBackground(audio, mode: mode.rawValue)
                entry.transcript = res.transcript ?? ""
                entry.action = res.action ?? ""
                entry.reply = res.reply ?? ""
                entry.status = (res.ok ?? false) ? "ok" : ("server: " + (res.error ?? "not ok"))
                var reply = (res.reply?.isEmpty == false ? res.reply! : (res.transcript ?? ""))
                if res.pending == true, let rid = res.request_id, !rid.isEmpty {
                    // Server returned the "Asking Grokkie..." placeholder: keep polling for the real answer.
                    await MainActor.run {
                        self.log("INFO", "Grokkie reply pending (\(rid)); polling /voice/reply")
                        self.lastVoiceStatus = "Asking Grokkie... waiting for the answer"
                    }
                    await MainActor.run { self.sendText("Asking Grokkie...") }
                    if let late = await WatchAPI.shared.waitForReply(rid, maxSeconds: 120, interval: 2.5) {
                        reply = late
                        entry.reply = late
                        entry.status = "ok (late reply)"
                        await MainActor.run { self.sendText(late) }
                    } else {
                        entry.status = "Grokkie did not answer within 120 s"
                        await MainActor.run { self.sendText("Grokkie did not answer yet") }
                    }
                } else if !reply.isEmpty {
                    await MainActor.run { self.sendText(reply) }
                } else {
                    await MainActor.run { self.sendText("No reply") }
                }
            } catch {
                entry.status = "failed: \(error.localizedDescription)"
                await MainActor.run { self.sendText("Grokkie offline: voice saved") }
                self.savePendingAudio(audio, mode: mode.rawValue)
            }
            await MainActor.run {
                self.lastVoiceStatus = entry.status
                self.voiceLog.insert(entry, at: 0)
                if self.voiceLog.count > 100 { self.voiceLog.removeLast(self.voiceLog.count - 100) }
                if let d = try? JSONEncoder().encode(self.voiceLog) {
                    UserDefaults.standard.set(d, forKey: Self.voiceLogKey)
                }
                self.log("INFO", "Voice result: \(entry.status) transcript=\(entry.transcript) reply=\(entry.reply)")
                if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
            }
        }
    }

    /// Keep audio that couldn't be uploaded (offline / boat) so nothing is lost.
    private func savePendingAudio(_ audio: Data, mode: String) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pending_voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "voice_\(Int(Date().timeIntervalSince1970))_\(mode).msbc"
        try? audio.write(to: dir.appendingPathComponent(name))
    }

    func clearVoiceLog() {
        voiceLog.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.voiceLogKey)
    }

    // MARK: read-only dial probe

    @Published private(set) var dialProbeStatus = ""
    @Published private(set) var dialProbeBusy = false
    @Published private(set) var dialProbeSummary = ""

    private var dialProbeCollecting = false
    private var dialProbeRX: [[String: String]] = []
    private var dialProbeTX: [[String: String]] = []

    private func recordDialProbePacket(_ b: [UInt8], channel: String) {
        guard dialProbeCollecting else { return }
        dialProbeRX.append([
            "channel": channel,
            "hex": ID208Protocol.hex(b),
        ])
    }

    /// Read-only queries only: 02 F0, 02 01, 02 02, V3 0x1A, V3 0x31, V3 0x06.
    /// Never sends 0xD1 file-transfer commands and never writes watch-face flash.
    func probeWatchFaces() {
        guard isConnected else {
            dialProbeStatus = "Watch not connected"
            return
        }
        guard !dialProbeBusy else { return }
        dialProbeBusy = true
        dialProbeStatus = "Probing watch faces (read-only)..."
        dialProbeSummary = ""
        dialProbeRX = []
        dialProbeTX = []
        dialProbeCollecting = true

        var queries: [(String, [UInt8])] = []
        queries.append(("02 F0 MTU", ID208Protocol.getMTU))
        queries.append(("02 01 device info", ID208Protocol.getDeviceInfo))
        queries.append(("02 02 function table", ID208Protocol.getFuncTable))
        v3Seq &+= 1
        queries.append(("V3 0x1A function table", ID208Protocol.v3FuncTable(seq: v3Seq)))
        v3Seq &+= 1
        queries.append(("V3 0x31 watchface list", ID208Protocol.watchfaceList(seq: v3Seq)))
        v3Seq &+= 1
        queries.append(("V3 0x06 dial list", ID208Protocol.dialListOld(seq: v3Seq)))

        for (label, bytes) in queries {
            dialProbeTX.append(["label": label, "hex": ID208Protocol.hex(bytes)])
            log("INFO", "Dial probe TX \(label): \(ID208Protocol.hex(bytes))")
            enqueue(Data(bytes))
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            self?.finishDialProbe()
        }
    }

    private func finishDialProbe() {
        dialProbeCollecting = false
        let packets = dialProbeRX.compactMap { item -> [UInt8]? in
            guard let hex = item["hex"] else { return nil }
            let parts = hex.split(separator: " ")
            return parts.compactMap { UInt8($0, radix: 16) }
        }
        let frames = ID208Protocol.reassembleV3(packets)
        var names: [String] = []
        var frameRows: [[String: Any]] = []
        for f in frames {
            let cmd = ID208Protocol.v3Command(f) ?? -1
            let found = (cmd == 0x31 || cmd == 0x06) ? ID208Protocol.extractASCIINames(f) : []
            for n in found where !names.contains(n) { names.append(n) }
            frameRows.append([
                "cmd": String(format: "0x%02X", cmd),
                "hex": ID208Protocol.hex(f),
                "names": found,
                "bytes": f.count,
            ])
        }

        var mtu: [String: Any] = [:]
        if let p = peripheral {
            let noResp = p.maximumWriteValueLength(for: .withoutResponse)
            let withResp = p.maximumWriteValueLength(for: .withResponse)
            mtu["without_response_max"] = noResp
            mtu["with_response_max"] = withResp
            mtu["att_mtu_estimate"] = noResp + 3
        }
        for pkt in packets where pkt.count >= 7 && pkt[0] == 0x02 && pkt[1] == 0xF0 {
            mtu["reply_hex"] = ID208Protocol.hex(pkt)
            mtu["status"] = Int(pkt[2])
            mtu["tx_mtu"] = Int(pkt[3]) | (Int(pkt[4]) << 8)
            if pkt.count >= 7 {
                mtu["rx_mtu"] = Int(pkt[5]) | (Int(pkt[6]) << 8)
            }
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let payload: [String: Any] = [
            "source": "id208-grokkie-ios",
            "read_only": true,
            "captured_at": iso.string(from: Date()),
            "device_name": deviceName,
            "connected": isConnected,
            "queries": dialProbeTX,
            "raw_rx": dialProbeRX,
            "v3_frames": frameRows,
            "dial_filenames": names,
            "mtu": mtu,
            "note": "Read-only dial probe. No 0xD1 transfer and no flash write.",
        ]

        let nameText = names.isEmpty ? "no dial filenames parsed" : names.joined(separator: ", ")
        dialProbeSummary = "Dials: \(nameText)\nRX packets: \(dialProbeRX.count) · V3 frames: \(frames.count)"
        dialProbeStatus = "Probe captured. Uploading..."

        Task { [weak self] in
            guard let self else { return }
            do {
                try await WatchAPI.shared.postDialProbe(payload)
                await MainActor.run {
                    self.dialProbeStatus = "Probe saved on KOHLSPC. \(nameText)"
                    self.dialProbeBusy = false
                }
            } catch {
                await MainActor.run {
                    self.dialProbeStatus = "Probe captured, upload failed: \(error.localizedDescription)"
                    self.dialProbeBusy = false
                }
            }
        }
    }

    // MARK: 0xD1 P&L Watch Face Upload + Hourly Sync

    private static let hourlyFaceSyncKey = "id208.hourlyFaceSync"
    private static let hourlyFaceUserSetKey = "id208.hourlyFaceUserSet"

    @Published private(set) var faceSyncBusy = false
    @Published private(set) var faceSyncProgress: Double = 0
    @Published private(set) var faceSyncStatus = ""
    @Published private(set) var lastFaceSyncAt: Date? = nil
    @Published var hourlyFaceSync: Bool = UserDefaults.standard.bool(forKey: WatchBLEManager.hourlyFaceSyncKey) {
        didSet {
            UserDefaults.standard.set(hourlyFaceSync, forKey: Self.hourlyFaceSyncKey)
            UserDefaults.standard.set(true, forKey: Self.hourlyFaceUserSetKey)
            if hourlyFaceSync && isConnected {
                startHourlyFaceTimer()
            } else {
                stopHourlyFaceTimer()
            }
        }
    }

    private enum D1Phase {
        case idle, waitingOrigSize, waitingStart, waitingPRN, sendingBatches, waitingEnd
    }

    private var d1Phase: D1Phase = .idle
    private var d1Payload: [UInt8] = []
    private var d1OriginalSize: UInt32 = 497278
    private var d1Checksum: UInt32 = 0
    private var d1ChunkSize: Int = 177
    private var d1BatchSize: Int = 10
    private var d1NextOffset: Int = 0
    private var d1Watchdog: DispatchWorkItem? = nil
    /// True while a partial final batch (< PRN packets) has been queued and we are
    /// waiting out the settle delay before sending D1 03 ourselves.
    private var d1PartialFinalPending = false
    private var hourlyFaceTimer: Timer? = nil
    private var faceBgTask: UIBackgroundTaskIdentifier = .invalid

    func startHourlyFaceTimer() {
        stopHourlyFaceTimer()
        guard hourlyFaceSync else { return }
        hourlyFaceTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            guard let self = self, self.isConnected, self.hourlyFaceSync, !self.faceSyncBusy, !self.streaming else { return }
            self.pushPnLWatchFace(manual: false)
        }
    }

    func stopHourlyFaceTimer() {
        hourlyFaceTimer?.invalidate()
        hourlyFaceTimer = nil
    }

    private func resetD1Watchdog(seconds: Double, label: String) {
        d1Watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.failFaceTransfer("Timed out waiting for \(label)")
        }
        d1Watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func endFaceBgTask() {
        if faceBgTask != .invalid {
            UIApplication.shared.endBackgroundTask(faceBgTask)
            faceBgTask = .invalid
        }
    }

    private func writeD1Direct(_ bytes: [UInt8]) {
        guard let p = peripheral, let c = writeChar else { return }
        let d = Data(bytes)
        let wt: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
        p.writeValue(d, for: c, type: wt)
    }

    private func abortFaceTransferOnDisconnect() {
        guard faceSyncBusy else { return }
        d1Watchdog?.cancel()
        d1Watchdog = nil
        d1Phase = .idle
        faceSyncBusy = false
        faceSyncStatus = "Disconnected during watch-face upload"
        endFaceBgTask()
    }

    private func failFaceTransfer(_ reason: String) {
        d1Watchdog?.cancel()
        d1Watchdog = nil
        let wasActive = d1Phase != .idle
        d1Phase = .idle
        faceSyncBusy = false
        faceSyncStatus = "Failed: \(reason)"
        log("ERR", "Watch-face upload failed: \(reason)")
        if wasActive && isConnected {
            log("INFO", "Sending D1 07 stopTransfer safety guard")
            writeD1Direct(ID208Protocol.d1StopTransfer)
        }
        endFaceBgTask()
    }

    func pushPnLWatchFace(manual: Bool = true) {
        guard isConnected, peripheral != nil, writeChar != nil else {
            faceSyncStatus = "Watch not connected"
            return
        }
        guard !faceSyncBusy else { return }
        guard !streaming else {
            faceSyncStatus = "Voice stream active; try again in a moment"
            return
        }

        faceSyncBusy = true
        faceSyncProgress = 0
        faceSyncStatus = "Downloading live P&L watch face..."
        faceBgTask = UIApplication.shared.beginBackgroundTask(withName: "id208.faceUpload") { [weak self] in
            self?.failFaceTransfer("iOS background time expired")
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                let (lzData, origSize) = try await WatchAPI.shared.fetchWatchFaceLZ(refresh: true)
                let sum32 = ID208Protocol.additiveSum32(lzData)
                await MainActor.run {
                    self.beginD1Transfer(lzData: lzData, originalSize: origSize, sum32: sum32, manual: manual)
                }
            } catch {
                await MainActor.run {
                    self.failFaceTransfer("Fetch error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func beginD1Transfer(lzData: Data, originalSize: UInt32, sum32: UInt32, manual: Bool) {
        guard isConnected, let p = peripheral, writeChar != nil else {
            failFaceTransfer("Watch disconnected before start")
            return
        }
        let maxNoResp = p.maximumWriteValueLength(for: .withoutResponse)
        // Confirmed ID208 Plus tx_mtu=180 -> 3-byte D1 02 00 header + 177-byte payload.
        let mtu = max(20, min(180, maxNoResp))
        d1ChunkSize = max(17, mtu - 3)
        d1BatchSize = 10
        d1Payload = Array(lzData)
        d1OriginalSize = originalSize
        d1Checksum = sum32
        d1NextOffset = 0
        d1PartialFinalPending = false
        d1Phase = .waitingOrigSize

        let kb = String(format: "%.1f KB", Double(lzData.count) / 1024.0)
        faceSyncStatus = "Starting upload (\(kb), chunk \(d1ChunkSize)B)..."
        log("INFO", String(format: "Watch-face D1 start (%@): orig=%u lz=%d sum32=0x%08X chunk=%d", manual ? "manual" : "hourly", originalSize, lzData.count, sum32, d1ChunkSize))

        // Conn-param boost required before D1 transfer
        writeD1Direct(ID208Protocol.connParamFast0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self = self, self.d1Phase == .waitingOrigSize else { return }
            self.writeD1Direct(ID208Protocol.connParamFast1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self = self, self.d1Phase == .waitingOrigSize else { return }
                let pkt = ID208Protocol.d1OriginalSize(originalSize: self.d1OriginalSize, compressionType: 0x02, fileName: "custom1.iwf.lz")
                self.log("TX", "D1 08 origSize=\(self.d1OriginalSize)")
                self.writeD1Direct(pkt)
                self.resetD1Watchdog(seconds: 6.0, label: "D1 08 ACK")
            }
        }
    }

    /// Sends D1 03 (endTransfer + checksum) exactly once. The watch decompresses the LZ
    /// payload and writes ~497 KB to flash before replying, so allow a generous 25 s.
    private func sendD1EndTransfer() {
        guard d1Phase == .sendingBatches, isConnected else { return }
        d1PartialFinalPending = false
        d1Phase = .waitingEnd
        faceSyncProgress = 0.98
        faceSyncStatus = "Verifying checksum on watch..."
        let pkt = ID208Protocol.d1EndTransfer(sum32: d1Checksum)
        log("TX", String(format: "D1 03 endTransfer sum32=0x%08X", d1Checksum))
        writeD1Direct(pkt)
        resetD1Watchdog(seconds: 25.0, label: "D1 03 END ACK")
    }

    private func sendNextD1Batch() {
        guard d1Phase == .sendingBatches, isConnected else { return }
        if d1NextOffset >= d1Payload.count {
            // Reached only after the D1 02 ACK of a final batch that was an exact
            // multiple of PRN packets (or an empty payload).
            sendD1EndTransfer()
            return
        }

        var chunks: [ArraySlice<UInt8>] = []
        var off = d1NextOffset
        for _ in 0..<d1BatchSize {
            if off >= d1Payload.count { break }
            let end = min(off + d1ChunkSize, d1Payload.count)
            chunks.append(d1Payload[off..<end])
            off = end
        }
        d1NextOffset = off

        for (idx, chunk) in chunks.enumerated() {
            let delay = Double(idx) * 0.012
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, self.d1Phase == .sendingBatches else { return }
                self.writeD1Direct(ID208Protocol.d1DataPacket(chunk))
            }
        }

        let frac = Double(d1NextOffset) / Double(max(1, d1Payload.count))
        faceSyncProgress = min(0.97, frac)
        faceSyncStatus = String(format: "Uploading P&L face... %d%% (%d/%d B)", Int(frac * 100), d1NextOffset, d1Payload.count)
        let sent = chunks.count
        if d1NextOffset >= d1Payload.count && sent < d1BatchSize {
            // Partial final batch (< PRN packets): the watch only emits a D1 02 batch ACK
            // every PRN packets, so no ACK will arrive for this tail. After the staggered
            // writes plus a short settle so the BLE write queue flushes, go straight to D1 03.
            let lastWriteDelay = Double(max(0, sent - 1)) * 0.012
            log("INFO", "Final D1 batch is partial (\(sent)/\(d1BatchSize) packets, ends at \(d1NextOffset)); not waiting for D1 02, sending D1 03 after settle")
            d1PartialFinalPending = true
            resetD1Watchdog(seconds: 25.0, label: "D1 03 END ACK (partial final batch)")
            DispatchQueue.main.asyncAfter(deadline: .now() + lastWriteDelay + 0.25) { [weak self] in
                guard let self = self, self.d1Phase == .sendingBatches else { return }
                self.sendD1EndTransfer()
            }
            return
        }
        resetD1Watchdog(seconds: 10.0, label: "D1 02 batch ACK at \(d1NextOffset)")
    }

    private func handleD1Response(_ b: [UInt8]) {
        guard b.count >= 3 else { return }
        let sub = b[1]
        let status = b[2]
        if d1Phase == .idle {
            log("RX", "D1 (idle) \(ID208Protocol.hex(b))")
            return
        }

        switch (d1Phase, sub) {
        case (.waitingOrigSize, 0x08):
            if status != 0 { failFaceTransfer("D1 08 rejected (err \(status))"); return }
            d1Phase = .waitingStart
            let pkt = ID208Protocol.d1StartTransfer(transferSize: UInt32(d1Payload.count), compressionType: 0x02, fileName: "custom1.iwf.lz")
            log("TX", "D1 01 start size=\(d1Payload.count)")
            writeD1Direct(pkt)
            resetD1Watchdog(seconds: 6.0, label: "D1 01 START ACK")

        case (.waitingStart, 0x01):
            if status != 0 { failFaceTransfer("D1 01 rejected (err \(status))"); return }
            d1Phase = .waitingPRN
            let pkt = ID208Protocol.d1SetPRN(UInt8(d1BatchSize))
            log("TX", "D1 05 PRN=\(d1BatchSize)")
            writeD1Direct(pkt)
            resetD1Watchdog(seconds: 6.0, label: "D1 05 PRN ACK")

        case (.waitingPRN, 0x05):
            if status != 0 { failFaceTransfer("D1 05 rejected (err \(status))"); return }
            d1Phase = .sendingBatches
            sendNextD1Batch()

        case (.sendingBatches, 0x02):
            if status != 0 { failFaceTransfer("D1 02 data error (err \(status))"); return }
            if d1PartialFinalPending {
                // Watch happened to ACK the partial final batch; the settle timer sends D1 03
                // once the last data packets have been written, so don't jump ahead here.
                log("RX", "D1 02 batch ACK for partial final batch; D1 03 follows after settle")
                return
            }
            sendNextD1Batch()

        case (.waitingEnd, 0x02):
            // Stray/late batch ACK (e.g. watch did ACK a partial final batch) while we are
            // already finishing: ignore it instead of treating it as unexpected.
            log("RX", "D1 02 batch ACK while waiting for D1 03 end ACK; ignored")

        case (.waitingEnd, 0x03):
            d1Watchdog?.cancel()
            d1Watchdog = nil
            if status != 0 { failFaceTransfer("D1 03 verify failed (err \(status))"); return }
            d1Phase = .idle
            faceSyncProgress = 1.0
            // Apply custom1.iwf via V3 0x08
            v3Seq &+= 1
            let applyPkt = ID208Protocol.v3ApplyWatchFace(fileName: "custom1.iwf", seq: v3Seq)
            log("TX", "V3 0x08 apply custom1.iwf")
            enqueue(Data(applyPkt))
            lastFaceSyncAt = Date()
            faceSyncBusy = false
            faceSyncStatus = "P&L watch face updated!"
            log("INFO", "Watch-face upload complete and applied (custom1.iwf)")
            // Default hourly sync ON automatically after first successful test unless user explicitly turned it off
            if !UserDefaults.standard.bool(forKey: Self.hourlyFaceUserSetKey) {
                hourlyFaceSync = true
            }
            endFaceBgTask()

        default:
            log("RX", String(format: "D1 unexpected sub=0x%02X status=%d phase=%@", sub, status, String(describing: d1Phase)))
        }
    }

}

extension WatchBLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("INFO", "Bluetooth state: \(central.state.rawValue)")
        if central.state == .poweredOn { reconnectSaved() }
        refreshState()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        log("INFO", "Restored by iOS in background")
        if let ps = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for p in ps {
                p.delegate = self
                peripheral = p
                deviceName = p.name ?? "ID208 Plus"
                if savedUUID == nil {
                    savedUUID = p.identifier
                    UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedPeripheralKey)
                }
                if p.state == .connected {
                    isConnected = true
                    if let svcs = p.services, !svcs.isEmpty {
                        for s in svcs {
                            for c in s.characteristics ?? [] {
                                if c.uuid == CBUUID(string: ID208Protocol.writeUUID) { writeChar = c }
                                if c.uuid == CBUUID(string: ID208Protocol.notifyUUID) {
                                    notifyChar = c
                                    if !c.isNotifying { p.setNotifyValue(true, for: c) }
                                    backgroundReady = c.isNotifying
                                }
                            }
                        }
                    } else {
                        p.discoverServices(nil)
                    }
                }
            }
        }
        refreshState()
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasService = services.contains(CBUUID(string: ID208Protocol.serviceUUID))
        let looksLikeWatch = hasService || advName.localizedCaseInsensitiveContains("ID208")
            || advName.localizedCaseInsensitiveContains("veryfit") || advName.localizedCaseInsensitiveContains("ID2")
        guard looksLikeWatch else { return }
        if !discovered.contains(where: { $0.identifier == p.identifier }) {
            discovered.append(p)
            log("INFO", "Found \(advName.isEmpty ? p.identifier.uuidString : advName) rssi \(RSSI)")
        }
        // Auto-pick the saved watch if it shows up again with a new identity.
        if let s = savedUUID, p.identifier == s, peripheral == nil { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        isConnected = true
        deviceName = p.name ?? "ID208 Plus"
        log("INFO", "Connected to \(deviceName)")
        p.delegate = self
        p.discoverServices(nil)
        refreshState()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("ERR", "Connect failed: \(error?.localizedDescription ?? "unknown")")
        isConnected = false
        if savedUUID == p.identifier && central.state == .poweredOn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.reconnectSaved() }
        }
        refreshState()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        isConnected = false
        backgroundReady = false
        stopPnLWeatherTimer()
        stopHourlyFaceTimer()
        abortFaceTransferOnDisconnect()
        writeChar = nil
        notifyChar = nil
        streaming = false
        streamActive = false
        txQueue.removeAll()
        txBusy = false
        log("INFO", "Disconnected\(error != nil ? ": " + error!.localizedDescription : "")")
        if savedUUID == p.identifier && central.state == .poweredOn {
            p.delegate = self
            central.connect(p, options: nil)   // pending reconnect
            log("INFO", "Auto-reconnect queued")
        }
        refreshState()
    }
}

extension WatchBLEManager: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        if let e = error { log("ERR", "Service discovery: \(e.localizedDescription)") }
        for s in p.services ?? [] {
            p.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == CBUUID(string: ID208Protocol.writeUUID) {
                writeChar = c
                logWriteLimits(p, c, when: "discovered")
            }
            if c.uuid == CBUUID(string: ID208Protocol.notifyUUID) || c.uuid == CBUUID(string: ID208Protocol.bulkNotifyUUID) {
                if c.uuid == CBUUID(string: ID208Protocol.notifyUUID) { notifyChar = c }
                p.setNotifyValue(true, for: c)
            }
        }
        if service.uuid == CBUUID(string: ID208Protocol.serviceUUID) {
            log("INFO", "ID208 service 0AF0 found; enabling notifications")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if let e = error { log("ERR", "Notify \(c.uuid): \(e.localizedDescription)"); return }
        log("INFO", "Notifications \(c.isNotifying ? "on" : "off") for \(c.uuid.uuidString.prefix(8))")
        if c.uuid == CBUUID(string: ID208Protocol.notifyUUID) {
            backgroundReady = c.isNotifying
            if c.isNotifying {
                enqueue(Data(ID208Protocol.getDeviceInfo))
                enqueue(Data(ID208Protocol.getBattery))
                // Turn on the watch's ANCS master switch + "Other" app notifications (VeryFit is gone).
                enableWatchANCS()
                // Ask for the v3 function table so the log shows which weather/notification features the watch reports.
                v3Seq &+= 1
                enqueue(Data(ID208Protocol.v3FuncTable(seq: v3Seq)))
                // Bot P&L -> Weather screen: sync shortly after connect, then every 5 minutes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in self?.syncPnLWeather() }
                startPnLWeatherTimer()
                startHourlyFaceTimer()
            }
            refreshState()
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let e = error { log("ERR", "RX error: \(e.localizedDescription)"); return }
        guard let d = c.value else { return }
        let chan = c.uuid == CBUUID(string: ID208Protocol.bulkNotifyUUID) ? "0AF2" : "0AF7"
        handle(d, channel: chan)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard let e = error else { return }
        // iOS reports write errors late (up to ~1 s), so name the largest recent write: an oversized
        // packet is the usual cause of "The request is not supported".
        let now = Date()
        let recent = recentWrites.filter { now.timeIntervalSince($0.time) < 3.0 }
        var detail = ""
        if let big = recent.max(by: { $0.len < $1.len }) {
            detail = String(format: "; largest write in last 3 s: %d bytes %@ %@ (%.2f s ago)",
                            big.len, big.type, big.head, now.timeIntervalSince(big.time))
        }
        log("ERR", "Write failed [\(c.uuid.uuidString.prefix(4))]: \(e.localizedDescription)" + detail)
    }

}
