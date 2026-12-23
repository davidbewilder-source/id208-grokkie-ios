# ID208Companion (Grokkie Watch)

Native SwiftUI + CoreBluetooth companion for the VeryFit **ID208 Plus**. Keeps the BLE link alive in the
background (`bluetooth-central`) so the watch's **Alexa button** works while the iPhone is locked.

## Flow
1. Watch sends `07 40 ...` -> echoed back on 0AF6.
2. Watch sends `11 10` (Alexa pressed) -> app replies `11 10 00` -> watch shows **Listening**.
3. `11 01` stream start, `11 02 <seq> AB 00 <171 B mSBC>` audio packets, `11 03` end.
4. App ACKs `11 03 00`, uploads raw mSBC to `POST /watch-api/voice?mode=auto|note|grokkie` on KOHLSPC
   (background URLSession), and pushes `reply` to the watch with legacy `05 03` (type 8, text in title, empty text).

## Build
GitHub Actions (`.github/workflows/build-ipa.yml`, `macos-latest`) runs XcodeGen on `project.yml`, builds unsigned
Release for iphoneos, and uploads `ID208Companion-unsigned.ipa` as artifact **ID208Companion-unsigned-ipa**.

## Install (AltStore, free Apple ID)
Download the artifact zip from the latest green run, unzip to get the `.ipa`, open it with AltStore on KOHLSPC
with the iPhone connected. No paid entitlements are used.

## First run on iPhone
Allow Bluetooth, tap **Connect / Scan**, pick **ID208 Plus**, tap **Bind (legacy)** if the watch shows the binding screen.
Then lock the phone and press Alexa.
