import Foundation

/// Byte-for-byte port of /workspace/veryfit-companion/python/protocol.py for the ID208 Plus.
enum ID208Protocol {
    static let serviceUUID = "00000AF0-0000-1000-8000-00805F9B34FB"
    static let writeUUID   = "00000AF6-0000-1000-8000-00805F9B34FB"
    static let notifyUUID  = "00000AF7-0000-1000-8000-00805F9B34FB"
    static let bulkNotifyUUID = "00000AF2-0000-1000-8000-00805F9B34FB"

    // Alexa / voice opcodes
    static let alexaPressed: [UInt8] = [0x11, 0x10]
    static let alexaAccept: [UInt8]  = [0x11, 0x10, 0x00]
    static let voiceEndAck: [UInt8]  = [0x11, 0x03, 0x00]

    static let getDeviceInfo: [UInt8] = [0x02, 0x01]
    static let getBattery: [UInt8]    = [0x02, 0x05]
    static let bindStart: [UInt8]     = [0x04, 0x01, 0xF1, 0x01, 0x01, 0x02, 0x02, 0x01, 0x00]

    /// protocol.legacy_message_chunks(title, text, msg_type, phone)
    /// Legacy chunked MSG 05 03 [total] [serial 1-based] + 16-byte payload, zero padded.
    /// Payload: type, textLen, phoneLen, titleLen, phone, title, text.
    static func legacyMessageChunks(title: String, text: String, msgType: UInt8 = 1, phone: String = "") -> [Data] {
        let tb = Array(clipChars(title, 200).utf8)
        let pb = Array(clipChars(phone, 20).utf8)
        let xb = Array(clipChars(text, 100).utf8)
        var payload: [UInt8] = [msgType, lenByte(xb.count), lenByte(pb.count), lenByte(tb.count)]
        payload += pb
        payload += tb
        payload += xb
        var chunks: [[UInt8]] = []
        var i = 0
        while i < payload.count {
            var c = Array(payload[i..<min(i + 16, payload.count)])
            while c.count < 16 { c.append(0) }
            chunks.append(c)
            i += 16
        }
        if chunks.isEmpty { chunks.append([UInt8](repeating: 0, count: 16)) }
        let total = UInt8(truncatingIfNeeded: chunks.count)
        return chunks.enumerated().map { idx, c in
            Data([0x05, 0x03, total, UInt8(truncatingIfNeeded: idx + 1)] + c)
        }
    }

    /// The ID208 Plus shows "ido test" when legacy `text` is non-empty, so the whole
    /// message goes in `title` with `text` empty, type 8 (WhatsApp icon).
    /// The legacy layout (Gadgetbridge ID115) caps each field at 20 characters, and the phone/contact
    /// field was left empty, so the watch labelled the sender "unknown". Send "Grokkie" as the contact.
    static let watchSender = "Grokkie"
    /// Max characters of message text per legacy notification (title field limit).
    static let watchPageChars = 20

    static func watchTextChunks(_ message: String) -> [Data] {
        legacyMessageChunks(title: message, text: "", msgType: 8, phone: watchSender)
    }

    /// Split a long reply into readable pages of at most watchPageChars characters, breaking at
    /// spaces where possible. Multi-page replies get a "1/3 " style prefix so the pages can be followed.
    static func watchPages(_ message: String, limit: Int = watchPageChars) -> [String] {
        let clean = message.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        if clean.isEmpty { return [] }
        if clean.count <= limit { return [clean] }
        // Reserve room for the page prefix ("1/2 " .. "10/10 ").
        let body = max(6, limit - 6)
        var pages: [String] = []
        var words = clean.split(separator: " ").map(String.init)
        var cur = ""
        while !words.isEmpty {
            var w = words.removeFirst()
            while w.count > body {
                if !cur.isEmpty { pages.append(cur); cur = "" }
                pages.append(String(w.prefix(body)))
                w = String(w.dropFirst(body))
            }
            if w.isEmpty { continue }
            if cur.isEmpty {
                cur = w
            } else if cur.count + 1 + w.count <= body {
                cur += " " + w
            } else {
                pages.append(cur)
                cur = w
            }
        }
        if !cur.isEmpty { pages.append(cur) }
        if pages.count <= 1 { return pages }
        return pages.enumerated().map { "\($0.offset + 1)/\(pages.count) " + $0.element }
    }

    /// Python str slicing counts characters (code points).
    static func clipChars(_ s: String, _ n: Int) -> String {
        let scalars = Array(s.unicodeScalars)
        if scalars.count <= n { return s }
        var v = String.UnicodeScalarView()
        for sc in scalars.prefix(n) { v.append(sc) }
        return String(v)
    }

    /// Truncate to at most n UTF-8 bytes without splitting a character.
    static func clipUTF8(_ s: String, _ n: Int) -> String {
        if s.utf8.count <= n { return s }
        var out = ""
        var used = 0
        for ch in s {
            let b = String(ch).utf8.count
            if used + b > n { break }
            out.append(ch)
            used += b
        }
        return out
    }

    private static func lenByte(_ n: Int) -> UInt8 { UInt8(truncatingIfNeeded: n) }

    static func hex(_ d: Data) -> String {
        d.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func hex(_ b: [UInt8]) -> String { hex(Data(b)) }

    // MARK: weather (IDO legacy weather protocol, command 0x0A)

    /// SET 03 2D weather push switch: AA = on, 55 = off (VeryFit capture; the stock setup sends off).
    static let weatherSwitchOn: [UInt8]  = [0x03, 0x2D, 0xAA, 0x00, 0x00, 0x00]
    static let weatherSwitchOff: [UInt8] = [0x03, 0x2D, 0x55, 0x00, 0x00, 0x00]
    /// City name: max 16 bytes (17-byte field including the terminating zero).
    static let weatherCityMaxBytes = 16

    /// VeryFit/IDO weather icon codes.
    static let weatherSunny: UInt8 = 1
    static let weatherCloudy: UInt8 = 2
    static let weatherRain: UInt8 = 4

    /// Temperature byte: sent as plain degrees C (VeryFit capture "0A 01 02 08 09 07 ..." = 8/9/7 C).
    /// Negative values go out as two's-complement int8. Clamped to -100...155.
    static func weatherTempByte(_ t: Int) -> UInt8 {
        let c = max(-100, min(155, t))
        return UInt8(bitPattern: Int8(truncatingIfNeeded: c))
    }

    struct WeatherDay: Equatable {
        var type: Int
        var maxTemp: Int
        var minTemp: Int
        init(type: Int, maxTemp: Int, minTemp: Int) { self.type = type; self.maxTemp = maxTemp; self.minTemp = minTemp }
    }

    /// 0A 01 today_type cur max min humidity uv aqi  [3 x (type max min)]  = 18 bytes.
    static func weatherForecastPacket(todayType: Int, current: Int, max: Int, min: Int,
                                      humidity: Int = 0, uv: Int = 0, aqi: Int = 0,
                                      future: [WeatherDay]) -> Data {
        var b: [UInt8] = [0x0A, 0x01, UInt8(truncatingIfNeeded: Swift.max(0, todayType)),
                          weatherTempByte(current), weatherTempByte(max), weatherTempByte(min),
                          UInt8(clamping: humidity), UInt8(clamping: uv), UInt8(clamping: aqi)]
        for i in 0..<3 {
            let d = i < future.count ? future[i] : WeatherDay(type: 0, maxTemp: 0, minTemp: 0)
            b += [UInt8(truncatingIfNeeded: Swift.max(0, d.type)), weatherTempByte(d.maxTemp), weatherTempByte(d.minTemp)]
        }
        return Data(b)
    }

    /// 0A 02 len name[17 zero-padded] = 20 bytes.
    static func weatherCityPacket(_ city: String) -> Data {
        var name = Array(clipUTF8(city, weatherCityMaxBytes).utf8)
        if name.count > weatherCityMaxBytes { name = Array(name.prefix(weatherCityMaxBytes)) }
        var b: [UInt8] = [0x0A, 0x02, UInt8(name.count)]
        b += name
        while b.count < 20 { b.append(0) }
        return Data(b)
    }

    // MARK: full-length watch messages (one multi-line alert, no 20-char paging)

    /// Longest message text sent in one legacy 05 03 alert. The SDK allows up to 250 bytes of
    /// content / 64 bytes of contact; 200 keeps normal Grokkie replies in a single alert.
    static let watchMessageMaxChars = 200

    /// One legacy 05 03 message carrying the whole text (split by the protocol itself into
    /// 16-byte chunks inside the same message: total/serial), sender "Grokkie".
    static func watchMessageChunks(_ message: String) -> [Data] {
        let clean = message.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !clean.isEmpty else { return [] }
        return legacyMessageChunks(title: clipChars(clean, watchMessageMaxChars), text: "", msgType: 8, phone: watchSender)
    }

    // MARK: v3 framing

    static func crc16CCITT(_ data: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for b in data {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : (crc << 1)
            }
        }
        return crc
    }

    /// 33 DA AD DA AD 01 lenLE cmdLE seqLE payload crcLE ; len = total frame - 3.
    static func buildV3(cmd: UInt16, seq: UInt16, payload: [UInt8] = []) -> [UInt8] {
        var body: [UInt8] = [0xDA, 0xAD, 0xDA, 0xAD, 0x01]
        let total = 12 + payload.count + 2
        let len = total - 3
        body += [UInt8(len & 0xFF), UInt8(len >> 8)]
        body += [UInt8(cmd & 0xFF), UInt8(cmd >> 8)]
        body += [UInt8(seq & 0xFF), UInt8(seq >> 8)]
        body += payload
        let crc = crc16CCITT(body)
        return [0x33] + body + [UInt8(crc & 0xFF), UInt8(crc >> 8)]
    }

    /// Split a long v3 frame for writes of at most maxLen bytes. Continuation pieces start with 0x33.
    static func splitV3Frame(_ frame: [UInt8], maxLen: Int) -> [Data] {
        let m = max(4, maxLen)
        if frame.count <= m { return [Data(frame)] }
        var out: [Data] = [Data(frame.prefix(m))]
        var off = m
        let chunk = max(1, m - 1)
        while off < frame.count {
            let end = min(frame.count, off + chunk)
            out.append(Data([0x33] + Array(frame[off..<end])))
            off = end
        }
        return out
    }

    /// Bytes per 0AF6 write for a long v3 frame.
    /// CoreBluetooth's maximumWriteValueLength(.withResponse) is 512 (ATT Long/Prepare Write), which the
    /// ID208 Plus 0AF6 rejects ("The request is not supported"). One ATT packet carries at most
    /// maximumWriteValueLength(.withoutResponse) = ATT MTU - 3 bytes, so chunks never exceed that.
    /// Gadgetbridge VeryFitSupport.write uses max(20, MTU - 3). If iOS reports nothing usable, use 20.
    static func v3WriteChunkLimit(withoutResponseMax: Int) -> Int {
        if withoutResponseMax < 20 || withoutResponseMax >= 512 { return 20 }
        return withoutResponseMax
    }

    static func isV3(_ b: [UInt8]) -> Bool {
        b.count >= 6 && b[0] == 0x33 && b[1] == 0xDA && b[2] == 0xAD && b[3] == 0xDA && b[4] == 0xAD
    }

    /// v3 cmd 0x1A: function table query.
    static func v3FuncTable(seq: UInt16) -> [UInt8] { buildV3(cmd: 0x001A, seq: seq) }

    // MARK: read-only dial probe queries (no 0xD1, no flash writes)

    /// GET MTU / BLE info. Read-only.
    static let getMTU: [UInt8] = [0x02, 0xF0]
    /// GET function table. Read-only.
    static let getFuncTable: [UInt8] = [0x02, 0x02]

    /// v3 cmd 0x31: installed watch-face list. Read-only query.
    static func watchfaceList(seq: UInt16) -> [UInt8] { buildV3(cmd: 0x0031, seq: seq) }

    /// v3 cmd 0x06: older dial-list query. Read-only.
    static func dialListOld(seq: UInt16) -> [UInt8] { buildV3(cmd: 0x0006, seq: seq) }

    static func v3Command(_ frame: [UInt8]) -> Int? {
        guard frame.count >= 10, isV3(frame) else { return nil }
        return Int(frame[8]) | (Int(frame[9]) << 8)
    }

    /// Pull printable ASCII runs (dial filenames) out of a reassembled v3 frame payload.
    static func extractASCIINames(_ frame: [UInt8], minLen: Int = 3) -> [String] {
        guard frame.count > 14 else { return [] }
        let payload = Array(frame[12..<(frame.count - 2)])
        var names: [String] = []
        var cur: [UInt8] = []
        func flush() {
            if cur.count >= minLen, let s = String(bytes: cur, encoding: .ascii) {
                names.append(s)
            }
            cur.removeAll()
        }
        for b in payload {
            if b >= 0x20 && b < 0x7F { cur.append(b) } else { flush() }
        }
        flush()
        return names
    }

    /// Reassemble v3 replies. Continuations start with 0x33 and drop that marker byte.
    static func reassembleV3(_ packets: [[UInt8]]) -> [[UInt8]] {
        var frames: [[UInt8]] = []
        var buf: [UInt8] = []
        var expected = 0
        for b in packets {
            if isV3(b) {
                expected = b.count >= 8 ? (Int(b[6]) | (Int(b[7]) << 8)) + 3 : b.count
                if b.count >= expected {
                    frames.append(Array(b.prefix(expected)))
                    buf = []
                } else {
                    buf = b
                }
            } else if !buf.isEmpty && b.first == 0x33 {
                buf += b.dropFirst()
                if buf.count >= expected {
                    frames.append(Array(buf.prefix(expected)))
                    buf = []
                }
            }
        }
        return frames
    }

    // MARK: v3 weather (cmd 0x003A) — Gadgetbridge VeryFitProtocol.weather layout

    static let weatherV3CityMaxBytes = 29

    /// V3 weather temperature byte: degrees C + 100 (so negatives fit).
    static func weatherV3TempByte(_ t: Int) -> UInt8 {
        UInt8(max(-100, min(155, t)) + 100)
    }

    static func weatherV3Body(city: String, type: Int, current: Int, max maxT: Int, min minT: Int,
                              future: [WeatherDay], date: Date = Date(), calendar: Calendar = Calendar.current) -> [UInt8] {
        let name = Array(clipUTF8(city, weatherV3CityMaxBytes).utf8.prefix(weatherV3CityMaxBytes))
        var body = [UInt8](repeating: 0, count: 201 + name.count)
        let c = calendar.dateComponents([.month, .day, .hour, .minute, .second, .weekday], from: date)
        let wd = c.weekday ?? 1 // Apple: 1 = Sunday
        body[0] = 0x03
        body[1] = UInt8(c.month ?? 1)
        body[2] = UInt8(c.day ?? 1)
        body[3] = UInt8(c.hour ?? 0)
        body[4] = UInt8(c.minute ?? 0)
        body[5] = UInt8(c.second ?? 0)
        body[6] = UInt8(wd == 1 ? 7 : wd - 1)
        body[7] = UInt8(truncatingIfNeeded: Swift.max(0, type))
        body[8] = weatherV3TempByte(current)
        body[9] = weatherV3TempByte(maxT)
        body[10] = weatherV3TempByte(minT)
        body[18] = 0x01   // sun-time entries
        body[19] = 0x30   // hourly entries (48)
        body[20] = 0x07   // day entries
        body[21] = UInt8(name.count)
        body[22] = 0x01
        let sun: [UInt8] = [6, 0, 18, 0]
        for i in 0..<4 { body[32 + i] = sun[i] }
        for i in 0..<Swift.min(5, future.count) {
            let f = future[i]
            body[180 + i * 3] = UInt8(truncatingIfNeeded: Swift.max(0, f.type))
            body[181 + i * 3] = weatherV3TempByte(f.maxTemp)
            body[182 + i * 3] = weatherV3TempByte(f.minTemp)
        }
        // Vendor copy of the tail inside the (unfilled) hourly run.
        body[112] = body[15]
        body[113] = body[16]
        body[114] = 0x01
        for i in 0..<4 { body[115 + i] = sun[i] }
        for i in 0..<Swift.min(5, future.count) {
            let f = future[i]
            body[119 + i * 3] = UInt8(truncatingIfNeeded: Swift.max(0, f.type))
            body[120 + i * 3] = weatherV3TempByte(f.maxTemp)
            body[121 + i * 3] = weatherV3TempByte(f.minTemp)
        }
        body[150] = UInt8(name.count)
        for i in 0..<name.count { body[151 + i] = name[i] }
        for i in 0..<name.count { body[201 + i] = name[i] }
        return body
    }

    static func weatherV3Frame(city: String, type: Int, current: Int, max maxT: Int, min minT: Int,
                               future: [WeatherDay], seq: UInt16, date: Date = Date()) -> [UInt8] {
        buildV3(cmd: 0x003A, seq: seq, payload: weatherV3Body(city: city, type: type, current: current,
                                                              max: maxT, min: minT, future: future, date: date))
    }

    // MARK: replies

    struct Battery { let level: Int; let voltageMV: Int; let status: Int }

    /// 02 05 reply: [2] type, [3:5] voltage mV LE, [5] status, [6] level %
    static func parseBattery(_ r: [UInt8]) -> Battery? {
        guard r.count >= 7, r[0] == 0x02, r[1] == 0x05 else { return nil }
        return Battery(level: Int(r[6]), voltageMV: Int(r[3]) | (Int(r[4]) << 8), status: Int(r[5]))
    }

    struct DeviceInfo { let deviceId: Int; let firmware: Int; let battery: Int; let paired: Int }

    // MARK: ANCS / notification-centre switches (so iOS notifications from this app reach the watch)

    /// GET 02 10 notification-centre status: reply 02 10 notify_switch item1 item2 call_switch call_delay [item3 ...].
    static let getNoticeStatus: [UInt8] = [0x02, 0x10]

    /// SET 03 30 notification-centre switch (IDO protocol_set_notice), padded to 20 bytes like VeryFit.
    /// notify_switch: 0x55 = master on (BLE/ANCS pairing, iOS), 0xAA = master off, 0x88 = set the per-app sub-switches.
    /// Per-app bits are 1 = on: notify_item1 bit1 SMS, bit2 email, ...; notify_item2 bit0 WhatsApp ... bit7 "Other".
    static let noticeMasterOn: UInt8 = 0x55
    static let noticeSetSubSwitches: UInt8 = 0x88
    /// notify_item2 with every app on, including bit 0 WhatsApp (0x01) and bit 7 "Other" (0x80).
    static let noticeItem2AllOn: UInt8 = 0xFF
    static let noticeItem1AllOn: UInt8 = 0xFE   // bit 0 is reserved/invalid

    static func noticeSwitchPacket(notifySwitch: UInt8, item1: UInt8 = noticeItem1AllOn,
                                   item2: UInt8 = noticeItem2AllOn, callSwitch: UInt8 = 0x00,
                                   callDelay: UInt8 = 0x00) -> [UInt8] {
        var b: [UInt8] = [0x03, 0x30, notifySwitch, item1, item2, callSwitch, callDelay]
        while b.count < 20 { b.append(0) }
        return b
    }

    /// CONTROL 06 30: open ANCS (tell the watch to act as the iPhone's ANCS notification consumer).
    static let openANCS: [UInt8] = [0x06, 0x30]

    /// Everything needed to let iPhone notifications from apps without their own switch (our
    /// sideloaded app falls under "Other") show on the watch, in send order:
    /// 1. 03 30 88 FE FF ...  set per-app sub-switches, all on (incl. "Other")
    /// 2. 03 30 55 FE FF ...  master notification switch on (iOS/ANCS)
    /// 3. 06 30               open ANCS
    /// 4. 02 10               read the switches back (logged in Media & Log)
    static func enableANCSOtherSequence() -> [[UInt8]] {
        [noticeSwitchPacket(notifySwitch: noticeSetSubSwitches),
         noticeSwitchPacket(notifySwitch: noticeMasterOn),
         openANCS,
         getNoticeStatus]
    }

    struct NoticeStatus { let notifySwitch: Int; let item1: Int; let item2: Int; let callSwitch: Int }

    /// 02 10 reply (also accepts the unsolicited 03 30 status push the watch sends on connect).
    static func parseNoticeStatus(_ r: [UInt8]) -> NoticeStatus? {
        guard r.count >= 5, (r[0] == 0x02 && r[1] == 0x10) || (r[0] == 0x03 && r[1] == 0x30) else { return nil }
        return NoticeStatus(notifySwitch: Int(r[2]), item1: Int(r[3]), item2: Int(r[4]),
                            callSwitch: r.count > 5 ? Int(r[5]) : -1)
    }

    static func describeNoticeStatus(_ s: NoticeStatus) -> String {
        let master: String
        switch s.notifySwitch {
        case 0x55: master = "master ON (0x55)"
        case 0xAA: master = "master OFF (0xAA)"
        case 0x88: master = "sub-switches mode (0x88)"
        default: master = String(format: "master 0x%02X", s.notifySwitch)
        }
        let other = (s.item2 & 0x80) != 0 ? "Other ON" : "Other OFF"
        let wa = (s.item2 & 0x01) != 0 ? "WhatsApp ON" : "WhatsApp OFF"
        return "\(master), \(other), \(wa) [item1 0x\(String(format: "%02X", s.item1)) item2 0x\(String(format: "%02X", s.item2))]"
    }

    /// 02 01 reply: [2:4] device_id LE, [4] firmware_version, [7] level %, [8] pair (1 = bound)
    static func parseDeviceInfo(_ r: [UInt8]) -> DeviceInfo? {
        guard r.count >= 8, r[0] == 0x02, r[1] == 0x01 else { return nil }
        return DeviceInfo(deviceId: Int(r[2]) | (Int(r[3]) << 8), firmware: Int(r[4]), battery: Int(r[7]),
                          paired: r.count > 8 ? Int(r[8]) : -1)
    }

    /// 04 01 reply: 04 01 00 0C 00 + MAC[6] + challenge[6]
    static func parseBindChallenge(_ r: [UInt8]) -> (mac: [UInt8], challenge: [UInt8])? {
        guard r.count >= 17, r[0] == 0x04, r[1] == 0x01 else { return nil }
        return (Array(r[5..<11]), Array(r[11..<17]))
    }

    /// 04 05 0C 00 + challenge[6] + (challenge XOR mac)[6]
    static func bindAuth(challenge: [UInt8], mac: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x04, 0x05, 0x0C, 0x00]
        out += challenge
        for i in 0..<6 { out.append(challenge[i] ^ mac[i]) }
        return out
    }

    // MARK: 0xD1 Watch-Face File Transfer (verified on ID208 Plus / ATS3085L)

    static let connParamFast0: [UInt8] = [0x03, 0x35, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    static let connParamFast1: [UInt8] = [0x03, 0x35, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    static let d1StopTransfer: [UInt8] = [0xD1, 0x07] + [UInt8](repeating: 0, count: 18)

    static func d1OriginalSize(originalSize: UInt32, compressionType: UInt8, fileName: String) -> [UInt8] {
        var out: [UInt8] = [
            0xD1, 0x08, 0xFF,
            UInt8(originalSize & 0xFF),
            UInt8((originalSize >> 8) & 0xFF),
            UInt8((originalSize >> 16) & 0xFF),
            UInt8((originalSize >> 24) & 0xFF),
            compressionType,
        ]
        out.append(contentsOf: fileName.utf8)
        return out
    }

    static func d1StartTransfer(transferSize: UInt32, compressionType: UInt8, fileName: String) -> [UInt8] {
        var out: [UInt8] = [
            0xD1, 0x01, 0xFF,
            UInt8(transferSize & 0xFF),
            UInt8((transferSize >> 8) & 0xFF),
            UInt8((transferSize >> 16) & 0xFF),
            UInt8((transferSize >> 24) & 0xFF),
            compressionType,
        ]
        out.append(contentsOf: fileName.utf8)
        return out
    }

    static func d1SetPRN(_ batchSize: UInt8 = 10) -> [UInt8] {
        return [0xD1, 0x05, batchSize]
    }

    static func d1DataPacket(_ chunk: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = [0xD1, 0x02, 0x00]
        out.append(contentsOf: chunk)
        return out
    }

    static func d1EndTransfer(sum32: UInt32) -> [UInt8] {
        var out: [UInt8] = [
            0xD1, 0x03,
            UInt8(sum32 & 0xFF),
            UInt8((sum32 >> 8) & 0xFF),
            UInt8((sum32 >> 16) & 0xFF),
            UInt8((sum32 >> 24) & 0xFF),
        ]
        out.append(contentsOf: [UInt8](repeating: 0, count: 14))
        return out
    }

    /// V3 0x08 APPLY_WATCHFACE: 1 flag byte (0x01) + 30-byte zero-padded ASCII filename (without .lz).
    static func v3ApplyWatchFace(fileName: String, seq: UInt16) -> [UInt8] {
        var payload: [UInt8] = [0x01]
        var nameBytes = Array(fileName.utf8.prefix(30))
        while nameBytes.count < 30 { nameBytes.append(0) }
        payload.append(contentsOf: nameBytes)
        return buildV3(cmd: 0x0008, seq: seq, payload: payload)
    }

    static func additiveSum32(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        for byte in data {
            sum &+= UInt32(byte)
        }
        return sum
    }
}
