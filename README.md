<p align="center"><img src="docs/images/icon.png" width="128" alt="DroidFinder icon"></p>

<h1 align="center">DroidFinder</h1>

<p align="center">Browse your Android phone on a Mac the way you browse folders in Finder.<br>
A small native macOS app written in Swift and SwiftUI.</p>

<p align="center"><a href="../../releases/latest"><b>Download the latest release</b></a> · by <a href="https://own.page/ivandenysenko">Ivan Denysenko</a></p>

<p align="center">
<img src="docs/images/1-finder.jpg" width="32%"> <img src="docs/images/2-connect.jpg" width="32%"> <img src="docs/images/3-quicklook.jpg" width="32%">
<img src="docs/images/4-search.jpg" width="32%"> <img src="docs/images/5-transfers.jpg" width="32%"> <img src="docs/images/6-phones.jpg" width="32%">
<img src="docs/images/7-phone-to-phone.jpg" width="32%"> <img src="docs/images/8-auto-open.jpg" width="32%">
</p>

## Features

- **Finder-style browsing:** sidebar with your favourite folders, list and icon views, sorting, back/forward, path bar.
- **Thumbnails** for photos and videos, and **Quick Look**: press Space to preview a file.
- **Search** the current folder or the whole phone, including subfolders.
- **Copy both ways:** drag and drop between DroidFinder and Finder, or use Copy to Mac / Upload. A transfers panel shows progress and speed, and lets you cancel.
- **Manage files** on the phone: new folder, rename, move (drag onto a folder, or ⌘X / ⌘V), delete.
- **Cable or Wi‑Fi:** over USB with ADB (USB debugging) or MTP (“File transfer”, works on any phone, no setup), or wirelessly with ADB (pair by QR code).
- **Several phones at once**, each in its own window, and **phone-to-phone** copying.
- **Opens by itself** when you plug a phone in (optional, in Settings).
- Shows how much storage is used and free on the phone.

## Requirements

- A Mac with Apple Silicon (M1 or newer) and macOS 14 Sonoma or later.
- An Android phone.
- Optional, for USB debugging and Wi‑Fi: [Android platform tools](https://developer.android.com/tools/releases/platform-tools) (`adb`), for example `brew install android-platform-tools`. DroidFinder does not include adb; without it, it uses MTP.

## Install

1. Download `DroidFinder-1.0.1.dmg` from [Releases](../../releases/latest), open it and drag DroidFinder into Applications.
2. The app is not signed with an Apple Developer ID yet, so macOS blocks it the first time.
   Open it once, then go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.
   (Or in Terminal: `xattr -dr com.apple.quarantine /Applications/DroidFinder.app`.)
3. Connect your phone with a USB cable and either
   - choose **File transfer** in the phone's USB notification (MTP), or
   - turn on **USB debugging** in Settings › System › Developer options (ADB, faster), and accept the prompt on the phone.

For Wi‑Fi: Connection › Connect via Wi‑Fi… (⇧⌘K).

Only one app can use a phone over MTP at a time, so quit Android File Transfer, OpenMTP or similar apps while using DroidFinder.

## Build from source

Needs Xcode and Homebrew's libmtp (`brew install libmtp`). Then open `DroidFinder.xcodeproj` and press ⌘R, or run `./scripts/make-dmg.sh` to build a DMG.
More in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Credits

Made by [Ivan Denysenko](https://own.page/ivandenysenko).
MTP support uses [libmtp](https://github.com/libmtp/libmtp) and [libusb](https://libusb.info) (LGPL‑2.1); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
The Android robot is reproduced or modified from work created and shared by Google and used according to terms described in the Creative Commons 3.0 Attribution License.
DroidFinder is not affiliated with Google or Apple.

## Feedback

Found a bug or have an idea? [Open an issue](../../issues), or find me at [own.page/ivandenysenko](https://own.page/ivandenysenko).

## License

[MIT](LICENSE)
