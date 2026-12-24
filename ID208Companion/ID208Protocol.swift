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
        let tb = Array(clipChars(title, 100).utf8)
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

    // MARK: replies

    struct Battery { let level: Int; let voltageMV: Int; let status: Int }

    /// 02 05 reply: [2] type, [3:5] voltage mV LE, [5] status, [6] level %
    static func parseBattery(_ r: [UInt8]) -> Battery? {
        guard r.count >= 7, r[0] == 0x02, r[1] == 0x05 else { return nil }
        return Battery(level: Int(r[6]), voltageMV: Int(r[3]) | (Int(r[4]) << 8), status: Int(r[5]))
    }

    struct DeviceInfo { let deviceId: Int; let firmware: Int; let battery: Int; let paired: Int }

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
}
