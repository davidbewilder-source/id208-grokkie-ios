import Foundation
func check(_ name: String, _ got: [Data], _ want: [String]) {
    let g = got.map { ID208Protocol.hex($0).lowercased() }
    if g == want { print("PASS \(name)") } else { print("FAIL \(name)\n got: \(g)\n want: \(want)"); exit(1) }
}
check("hello", ID208Protocol.watchTextChunks("Hello from Grokkie"), [
 "05 03 02 01 08 00 00 12 48 65 6c 6c 6f 20 66 72 6f 6d 20 47",
 "05 03 02 02 72 6f 6b 6b 69 65 00 00 00 00 00 00 00 00 00 00"])
check("bots", ID208Protocol.watchTextChunks("Bots: APEX paper: 1595 trades, PnL -2046.83 | Sniper running: monkey,grad,fade,pool_monkey, 0 open | 2x running: 140-225, 4.82u"), [
 "05 03 07 01 08 00 00 64 42 6f 74 73 3a 20 41 50 45 58 20 70",
 "05 03 07 02 61 70 65 72 3a 20 31 35 39 35 20 74 72 61 64 65",
 "05 03 07 03 73 2c 20 50 6e 4c 20 2d 32 30 34 36 2e 38 33 20",
 "05 03 07 04 7c 20 53 6e 69 70 65 72 20 72 75 6e 6e 69 6e 67",
 "05 03 07 05 3a 20 6d 6f 6e 6b 65 79 2c 67 72 61 64 2c 66 61",
 "05 03 07 06 64 65 2c 70 6f 6f 6c 5f 6d 6f 6e 6b 65 79 2c 20",
 "05 03 07 07 30 20 6f 70 65 6e 20 7c 00 00 00 00 00 00 00 00"])
let uni = String(repeating: "é", count: 60) + "漢字 test"
check("unicode", ID208Protocol.watchTextChunks(uni), [
 "05 03 09 01 08 00 00 83 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 02 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 03 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 04 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 05 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 06 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 07 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9",
 "05 03 09 08 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 c3 a9 e6 bc a2 e5",
 "05 03 09 09 ad 97 20 74 65 73 74 00 00 00 00 00 00 00 00 00"])
print("all protocol checks passed")
