import Foundation
func check(_ name: String, _ got: [Data], _ want: [String]) {
    let g = got.map { ID208Protocol.hex($0).lowercased() }
    if g == want { print("PASS \(name)") } else { print("FAIL \(name)\n got: \(g)\n want: \(want)"); exit(1) }
}
func checkPages(_ name: String, _ got: [String], _ want: [String]) {
    if got == want { print("PASS \(name)") } else { print("FAIL \(name)\n got: \(got)\n want: \(want)"); exit(1) }
}
// Legacy 05 03 with phone/contact = "Grokkie" (07 bytes) so the watch no longer shows "unknown".
check("hello", ID208Protocol.watchTextChunks("Hello from Grokkie"), [
 "05 03 02 01 08 00 07 12 47 72 6f 6b 6b 69 65 48 65 6c 6c 6f",
 "05 03 02 02 20 66 72 6f 6d 20 47 72 6f 6b 6b 69 65 00 00 00"])
check("bots", ID208Protocol.watchTextChunks("Bots: APEX paper: 1595 trades, PnL -2046.83 | Sniper running: monkey,grad,fade,pool_monkey, 0 open | 2x running: 140-225, 4.82u"), [
 "05 03 07 01 08 00 07 64 47 72 6f 6b 6b 69 65 42 6f 74 73 3a",
 "05 03 07 02 20 41 50 45 58 20 70 61 70 65 72 3a 20 31 35 39",
 "05 03 07 03 35 20 74 72 61 64 65 73 2c 20 50 6e 4c 20 2d 32",
 "05 03 07 04 30 34 36 2e 38 33 20 7c 20 53 6e 69 70 65 72 20",
 "05 03 07 05 72 75 6e 6e 69 6e 67 3a 20 6d 6f 6e 6b 65 79 2c",
 "05 03 07 06 67 72 61 64 2c 66 61 64 65 2c 70 6f 6f 6c 5f 6d",
 "05 03 07 07 6f 6e 6b 65 79 2c 20 30 20 6f 70 65 6e 20 7c 00"])
let uni = String(repeating: "é", count: 60) + "漢字 test"
check("unicode", ID208Protocol.watchTextChunks(uni), [
 "05 03 09 01 08 00 07 83 47 72 6f 6b 6b 69 65 c3 a9 c3 a9 c3",
 "05 03 09 02 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 03 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 04 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 05 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 06 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 07 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 08 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3",
 "05 03 09 09 a9 c3 a9 e6 bc a2 e5 ad 97 20 74 65 73 74 00 00"])
checkPages("short", ID208Protocol.watchPages("Asking Grokkie..."), ["Asking Grokkie..."])
checkPages("reply", ID208Protocol.watchPages("Hey Kohl, Grokkie here. What can I do for you?"),
           ["1/4 Hey Kohl,", "2/4 Grokkie here.", "3/4 What can I do", "4/4 for you?"])
let many = ID208Protocol.watchPages("Bots: APEX paper: 1595 trades, PnL -2046.83 | Sniper running: monkey,grad,fade,pool_monkey, 0 open | 2x running: 140-225, 4.82u")
if many.allSatisfy({ $0.count <= 20 }) { print("PASS page length <= 20 (\(many.count) pages)") } else { print("FAIL page too long: \(many)"); exit(1) }
func checkData(_ name: String, _ got: Data, _ want: String) {
    let g = ID208Protocol.hex(got).lowercased()
    if g == want { print("PASS \(name)") } else { print("FAIL \(name)\n got: \(g)\n want: \(want)"); exit(1) }
}
// VeryFit capture set_push_weather_on.txt: city "London"
checkData("weather city London", ID208Protocol.weatherCityPacket("London"),
          "0a 02 06 4c 6f 6e 64 6f 6e 00 00 00 00 00 00 00 00 00 00 00")
// VeryFit capture: 0A 01 02 08 09 07 5B 00 00 02 0E 08 02 10 09 02 0F 09
checkData("weather forecast capture", ID208Protocol.weatherForecastPacket(
    todayType: 2, current: 8, max: 9, min: 7, humidity: 0x5B,
    future: [.init(type: 2, maxTemp: 14, minTemp: 8), .init(type: 2, maxTemp: 16, minTemp: 9), .init(type: 2, maxTemp: 15, minTemp: 9)]),
    "0a 01 02 08 09 07 5b 00 00 02 0e 08 02 10 09 02 0f 09")
checkData("weather switch on", Data(ID208Protocol.weatherSwitchOn), "03 2d aa 00 00 00")
// Bot P&L label is clipped to 16 bytes; negative temps are two's complement.
checkData("weather city pnl", ID208Protocol.weatherCityPacket("A99 +0 P-427"),
          "0a 02 0c 41 39 39 20 2b 30 20 50 2d 34 32 37 00 00 00 00 00")
checkData("weather city clip", ID208Protocol.weatherCityPacket("ABCDEFGHIJKLMNOPQRST"),
          "0a 02 10 41 42 43 44 45 46 47 48 49 4a 4b 4c 4d 4e 4f 50 00")
checkData("weather negative temps", ID208Protocol.weatherForecastPacket(
    todayType: 4, current: 99, max: 99, min: 99,
    future: [.init(type: 2, maxTemp: 99, minTemp: -8), .init(type: 1, maxTemp: 99, minTemp: 13)]),
    "0a 01 04 63 63 63 00 00 00 04 63 f8 01 63 0d 00 00 00")
// Full reply in ONE legacy 05 03 message: 4 chunks of the same message (total 04, serial 1..4), sender Grokkie.
let fullReply = "Hey Kohl, Grokkie here. What can I do for you?"
check("full message one alert", ID208Protocol.watchMessageChunks(fullReply), [
 "05 03 04 01 08 00 07 2e 47 72 6f 6b 6b 69 65 48 65 79 20 4b",
 "05 03 04 02 6f 68 6c 2c 20 47 72 6f 6b 6b 69 65 20 68 65 72",
 "05 03 04 03 65 2e 20 57 68 61 74 20 63 61 6e 20 49 20 64 6f",
 "05 03 04 04 20 66 6f 72 20 79 6f 75 3f 00 00 00 00 00 00 00"])
let longMsg = String(repeating: "abcde ", count: 50) // 300 chars -> clipped to 200
let longChunks = ID208Protocol.watchMessageChunks(longMsg)
if longChunks.count > 1 && longChunks.allSatisfy({ $0.count == 20 }) && longChunks[0][2] == UInt8(longChunks.count) {
    print("PASS long message chunked within one alert (\(longChunks.count) chunks)")
} else { print("FAIL long message chunks"); exit(1) }

// V3 weather frame (cmd 0x003A), fixed time 2026-12-24 14:30:00 UTC (Thursday).
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
var dc = DateComponents(); dc.year = 2026; dc.month = 12; dc.day = 24; dc.hour = 14; dc.minute = 30; dc.second = 0
let fixed = utc.date(from: dc)!
let wbody = ID208Protocol.weatherV3Body(city: "A99 +0 P-464", type: 2, current: 99, max: 99, min: 99,
    future: [.init(type: 2, maxTemp: 99, minTemp: 0), .init(type: 2, maxTemp: 99, minTemp: 0), .init(type: 2, maxTemp: 99, minTemp: -8)],
    date: fixed, calendar: utc)
let wframe = ID208Protocol.buildV3(cmd: 0x003A, seq: 1, payload: wbody)
let wantWeather = "33 da ad da ad 01 e0 00 3a 00 01 00 03 0c 18 0e 1e 00 04 02 c7 c7 c7 00 00 00 00 00 00 00 01 30 07 0c 01 00 00 00 00 00 00 00 00 00 06 00 12 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 06 00 12 00 02 c7 64 02 c7 64 02 c7 5c 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 0c 41 39 39 20 2b 30 20 50 2d 34 36 34 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 02 c7 64 02 c7 64 02 c7 5c 00 00 00 00 00 00 00 00 00 00 00 00 41 39 39 20 2b 30 20 50 2d 34 36 34 83 00"
checkData("v3 weather frame", Data(wframe), wantWeather)
if wbody.count == 213 && wframe.count == 227 { print("PASS v3 weather sizes") } else { print("FAIL v3 weather sizes \(wbody.count) \(wframe.count)"); exit(1) }
let pieces = ID208Protocol.splitV3Frame(wframe, maxLen: 20)
let wantPieces = [
 "33 da ad da ad 01 e0 00 3a 00 01 00 03 0c 18 0e 1e 00 04 02",
 "33 c7 c7 c7 00 00 00 00 00 00 00 01 30 07 0c 01 00 00 00 00",
 "33 00 00 00 00 00 06 00 12 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 00 00 00 00 00 00 00 00 01 06 00 12 00 02 c7 64",
 "33 02 c7 64 02 c7 5c 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 00 00 00 00 00 00 0c 41 39 39 20 2b 30 20 50 2d",
 "33 34 36 34 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "33 00 02 c7 64 02 c7 64 02 c7 5c 00 00 00 00 00 00 00 00 00",
 "33 00 00 00 41 39 39 20 2b 30 20 50 2d 34 36 34 83 00"
]
check("v3 split 20", pieces, wantPieces)
if ID208Protocol.v3WriteChunkLimit(withoutResponseMax: 512) == 20 && ID208Protocol.v3WriteChunkLimit(withoutResponseMax: 182) == 182
    && ID208Protocol.v3WriteChunkLimit(withoutResponseMax: 20) == 20 && ID208Protocol.v3WriteChunkLimit(withoutResponseMax: 0) == 20 {
    print("PASS v3 chunk limit never uses 512")
} else { print("FAIL v3 chunk limit"); exit(1) }
let bigPieces = ID208Protocol.splitV3Frame(wframe, maxLen: ID208Protocol.v3WriteChunkLimit(withoutResponseMax: 182))
if bigPieces.allSatisfy({ $0.count <= 182 }) && bigPieces.count == 2 { print("PASS v3 split 182") } else { print("FAIL v3 split 182 \(bigPieces.map { $0.count })"); exit(1) }
// Reassembly check: strip continuation markers and compare with the frame.
var re = [UInt8](pieces[0])
for p in pieces.dropFirst() { re += Array([UInt8](p).dropFirst()) }
if re == wframe { print("PASS v3 split reassembly") } else { print("FAIL v3 split reassembly"); exit(1) }
checkData("v3 func table query", Data(ID208Protocol.v3FuncTable(seq: 1)), "33 da ad da ad 01 0b 00 1a 00 01 00 0c ac")
// ANCS / notification-centre switches.
checkData("notice sub-switches all on", Data(ID208Protocol.noticeSwitchPacket(notifySwitch: ID208Protocol.noticeSetSubSwitches)),
          "03 30 88 fe ff 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00")
checkData("notice master on", Data(ID208Protocol.noticeSwitchPacket(notifySwitch: ID208Protocol.noticeMasterOn)),
          "03 30 55 fe ff 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00")
let ancsSeq = ID208Protocol.enableANCSOtherSequence()
check("enable ancs other sequence", ancsSeq.map { Data($0) }, [
 "03 30 88 fe ff 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "03 30 55 fe ff 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
 "06 30",
 "02 10"])
if (ID208Protocol.noticeItem2AllOn & 0x80) != 0 && (ID208Protocol.noticeItem2AllOn & 0x01) != 0 {
    print("PASS item2 includes Other (bit7) and WhatsApp (bit0)")
} else { print("FAIL item2 bits"); exit(1) }
checkData("get notice status", Data(ID208Protocol.getNoticeStatus), "02 10")
if let st = ID208Protocol.parseNoticeStatus([0x02, 0x10, 0xAA, 0x00, 0x00, 0x55, 0x00]) {
    let d = ID208Protocol.describeNoticeStatus(st)
    if d.hasPrefix("master OFF (0xAA), Other OFF, WhatsApp OFF") { print("PASS notice status parse: \(d)") }
    else { print("FAIL notice status parse: \(d)"); exit(1) }
} else { print("FAIL notice status parse nil"); exit(1) }
if let st = ID208Protocol.parseNoticeStatus([0x02, 0x10, 0x55, 0xFE, 0xFF, 0x55]),
   ID208Protocol.describeNoticeStatus(st).hasPrefix("master ON (0x55), Other ON, WhatsApp ON") {
    print("PASS notice status on")
} else { print("FAIL notice status on"); exit(1) }
print("all protocol checks passed")


check("mtu query", [Data(ID208Protocol.getMTU)], ["02 f0"])
check("func table query", [Data(ID208Protocol.getFuncTable)], ["02 02"])
check("watchface list v3 0x31", [Data(ID208Protocol.watchfaceList(seq: 1))], ["33 da ad da ad 01 0b 00 31 00 01 00 5d 85"])
check("dial list v3 0x06", [Data(ID208Protocol.dialListOld(seq: 1))], ["33 da ad da ad 01 0b 00 06 00 01 00 99 f8"])
