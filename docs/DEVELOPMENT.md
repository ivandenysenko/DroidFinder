# DroidFinder — developer notes

How the app works inside, how to build it, and the scripts used for the icon, the screenshots and the promo video.
For what the app does and how to install it, see the [README](../README.md).
Author: [Ivan Denysenko](https://own.page/ivandenysenko).

## Run
- Open `DroidFinder.xcodeproj` in Xcode and press ⌘R, or
- launch the built app: `build/DroidFinder.app` (rebuild with
  `xcodebuild -project DroidFinder.xcodeproj -scheme DroidFinder -configuration Release -derivedDataPath build/DerivedData build`).

## Connection protocols
- **ADB** (USB debugging on): faster for many small files, sees more folders. Needs `adb` (looked up in /opt/homebrew/bin, ~/Library/Android/sdk/platform-tools, /usr/local/bin, $ANDROID_HOME, $PATH).
- **MTP** (phone set to “File transfer”, no debugging needed): works with any Android phone. Uses libmtp, linked statically into the app.
- Menu **Connection**: Automatic (ADB first, then MTP), ADB Only, MTP Only. The active protocol is shown as a badge next to the phone in the sidebar, in the window subtitle, in the bottom bar (click it to switch) and on each transfer.
- **ADB over Wi-Fi** (blue WI-FI badge): Connection › Connect via Wi-Fi… (⇧⌘K). Switch a USB-connected phone to Wi-Fi (`adb tcpip 5555` + `adb connect`), pair with Android 11+ Wireless debugging by QR code or pairing code, or connect to an address. Saved addresses are retried automatically when no phone is connected. USB is preferred when both are present. macOS asks for Local Network access the first time; if it was denied, enable DroidFinder in System Settings › Privacy & Security › Local Network.
- Only one app can use a phone over MTP at a time: quit Android File Transfer / OpenMTP / MacDroid while DroidFinder uses MTP.

## Building
Building needs Homebrew's libmtp and libusb (`brew install libmtp`); they are linked statically, so the built app does not need Homebrew at runtime.

## Features
- Detects connect/disconnect every 2 s; explains "unauthorized" (accept the USB debugging prompt).
- Sidebar: phone + folders (default Camera, Download, Pictures, Movies, Documents, Music). Add a folder with its context menu › Add to Sidebar, Go › Add Current Folder to Sidebar (⌃⌘T) or by dragging it onto the sidebar; drag to reorder; right-click › Remove from Sidebar.
- List view: name, date, size, kind; column sorting; back/forward (⌘[ ⌘]), ⌘↑ enclosing folder, path bar.
- Several phones at once: every connected phone is listed under Phones in the sidebar (badge = ADB / WI-FI / MTP). Click one to switch, or right-click › Open in New Window; File › New Window opens the next phone not shown yet. A phone connected by USB and Wi-Fi at the same time is shown once (matched by serial number).
- Phone-to-phone copy: drag files from one phone's window to another's, or ⌘X in one and ⌘V in the other (copy, then delete the original). Files go through a temporary folder on the Mac, which is removed afterwards.
- Sort by name, date, size or kind (list: click a column header; both views: toolbar ↑↓ button or View › Sort By, ⌃⌥⌘1–4). The choice is remembered.
- Icon view (⌘2) with thumbnails for photos and videos; list view (⌘1). Thumbnails: ADB uses the JPEG's embedded EXIF thumbnail (first 128 KB), else the whole photo (≤25 MB), else Android's MediaStore thumbnail (also used for videos); MTP uses the MTP thumbnail (photos only). Cached in ~/Library/Caches/com.vidyatek.DroidFinder/Thumbnails.
- Quick Look: Space (or double-click a file) downloads the selection to ~/Library/Caches/…/Previews (pruned after a day) and shows it in the system Quick Look panel.
- Search (⌘F): filters the current folder instantly, or “Including Subfolders” searches the whole subtree (ADB: one `find`, matched on the Mac so Cyrillic is case-insensitive; MTP: folder walk with streamed results). A Location column appears; context menu › Show in Enclosing Folder.
- Move within the phone: drag items onto a folder (list or icon view), or Cut (⌘X) and Paste (⌘V) in another folder. ⌘V with files copied in Finder uploads them.
- Auto-open: DroidFinder › Settings… › “Open DroidFinder automatically”. Registers a login agent (SMAppService) that starts the app hidden at login; it watches USB (IOKit) and opens the window when a phone appears. Closing the window keeps it running in the background.
- Drag from the list to Finder (file promises → `adb pull`), drag from Finder into the list or onto a folder row (`adb push`).
- Toolbar/context menu: Copy to Mac… (⇧⌘C), Upload… (⌘U), New Folder (⇧⌘N), Rename (Return), Delete (⌘⌫, with confirmation), Refresh (⌘R). Show hidden files: ⇧⌘. 
- Sidebar shows phone storage: used / total and free space (refreshed on every folder load and after uploads/deletes).
- Transfers panel: queue, per-file + overall progress, bytes, speed, ETA, cancel. Copies go to `name.part` and are renamed when complete; cancelled/failed copies are removed.

## Code
- `Backend.swift` – `PhoneBackend` protocol shared by both connections
- `ADB.swift` – ADB backend: locating adb, shell quoting, listing, transfers
- `Credits.swift` – About panel with credits; Help menu links to the GitHub page, issues and the author’s page
- `MTP.swift` – MTP backend on libmtp (serial queue, path→object-id cache, progress callbacks)
- `DroidFinder-Bridging-Header.h` – imports libmtp into Swift
- `TransferManager.swift` – queued pull/push with progress polling and cancel
- `DeviceManager.swift` – polls ADB and MTP every 2 s, one backend per phone (identity = serial number), shared cut state
- `BrowserModel.swift` – one per window: selected phone, navigation, sorting, file operations, phone-to-phone copy
- `FileTableView.swift` – NSTableView list; `FileGridView.swift` – NSCollectionView icon view
- `FileActions.swift` – drag & drop, context menu, keys and cut/paste shared by both views
- `Thumbnails.swift` – thumbnail loader + memory/disk cache; `QuickLook.swift` – Quick Look panel
- `WiFiManager.swift`, `WiFiSheet.swift` – ADB over Wi-Fi (tcpip, QR/code pairing, saved addresses, restarting a stuck adb)
- `FolderViews.swift` – view mode and sorting remembered per phone and folder (in the app's preferences), plus the defaults
- `PhoneFinder.swift` – finds Wireless debugging phones through macOS Bonjour, because a long-running adb server can stop seeing them
- `AppController.swift` – app delegate: background mode, USB watcher, login item (`SMAppService.mainApp`; a login launch is recognised by its Apple event and stays windowless). `Support/com.vidyatek.DroidFinder.agent.plist` is the launch agent of version 1.0, still copied into Contents/Library/LaunchAgents by a build phase only so that updated apps can unregister it
- `ContentView.swift`, `TransfersPanel.swift`, `DroidFinderApp.swift` – UI

## App icon
`swift scripts/make-icon.swift <artwork.png> DroidFinder/Assets.xcassets/AppIcon.appiconset --plate` rebuilds every icon size from artwork on a white background: it cuts the background out (soft edges, no white halo) and puts the art on a white rounded-square plate on Apple's 1024 grid. The plate matters on macOS 26: an icon without one is shown shrunk inside a grey plate. Without `--plate` you get the transparent cut-out (`build/icon-transparent-1024.png`, for the website).
The Android robot is CC BY 3.0 (Google); the attribution is in the About panel.

## Distribution (DMG)
`./scripts/make-dmg.sh` builds Release and creates `build/DroidFinder-<version>.dmg` (app + Applications shortcut).

Current limits:
- **Signing:** the app is ad-hoc signed (no Apple Developer ID), so other Macs' Gatekeeper blocks it. Users must open it once via
  System Settings › Privacy & Security › “Open Anyway”, or run `xattr -dr com.apple.quarantine /Applications/DroidFinder.app`.
  For a clean install experience: Apple Developer Program ($99/yr) → sign with “Developer ID Application”, enable Hardened Runtime,
  notarize with `xcrun notarytool submit … --wait`, then `xcrun stapler staple` the DMG.
- **Architecture:** Apple Silicon (arm64) only, because Homebrew's libmtp/libusb are arm64. Intel support needs universal builds of both libraries.
- **License:** libmtp and libusb are LGPL-2.1 and linked statically. That is allowed because this app's full source is public,
  so anyone can rebuild it against their own copy of the libraries (see THIRD_PARTY_NOTICES.md).

## Debugging

`defaults write com.vidyatek.DroidFinder debugSeparateTransports -bool YES` shows a phone connected by USB and Wi-Fi as two phones, to try the multi-phone features with one device. `defaults delete com.vidyatek.DroidFinder debugSeparateTransports` turns it off.

## Screenshots

`swift scripts/promo/shots.swift <work dir> <out dir> [en]` makes the 1080×1350 feature screenshots (README images: `en`) from frames of the recorded demo takes.

## Promo video

`scripts/promo/` rebuilds the promo video (`build/DroidFinder-ad.mp4`) from a demo mode that only exists in Debug builds:

1. `scripts/promo/make-demo-content.sh` — two demo phones with generated photos, videos and documents in `~/Library/Caches/DroidFinderDemo`.
2. Launch the Debug build with `--demo` (`scripts/promo/relaunch-demo.sh 0`). It shows the demo phones only, and the file panels for Copy to Mac / Upload are skipped.
3. `democtl record <file.mov>` / `democtl stop` record the app's own windows over a backdrop with a smoothed cursor; long pauses are cut automatically. `democtl phones N` connects demo phones, `democtl layout 1|2` arranges the windows.
4. Extract each take to frames (`ffmpeg -i takes/s1.mov -q:v 2 frames/s1/%04d.jpg`, likewise s2…s6), then:
   - `swiftc -O scripts/promo/compose.swift -o compose && ./compose <dir> ad.mov [en|uk]` — the ad cut (`uk` = Ukrainian captions, `build/DroidFinder-ad-uk.mp4`): beat-timed scenes (110 BPM), eased camera moves, animated Avenir Next captions, end title. Scene timings and captions are at the top of the file.
   - `swiftc -O scripts/promo/music.swift -o music && ./music music.wav 21` — the original background track (21 bars).
   - Mux: `ffmpeg -i ad.mov -i music.wav -filter_complex "[1:a]atrim=0:46.8,afade=t=out:st=45.4:d=1.4,loudnorm=I=-16[a]" -map 0:v -map "[a]" -c:v libx264 -crf 17 -c:a aac build/DroidFinder-ad.mp4`
   - The first, plainer version (title cards, no music) came from `cards.swift` + `assemble.py`.
