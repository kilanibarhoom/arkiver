# Reels — an Instagram reel organizer for iPhone

Share an Instagram reel to the app, drop it into a category you made, and later watch your saved reels in a full-screen, swipeable, autoplaying player — without scrolling the Instagram feed.

> **Personal project.** It is not affiliated with or endorsed by Instagram/Meta, and it is not meant for the App Store. Use it for your own saved reels only.

## Features

- **Share-sheet extension** — in Instagram tap *Share → Reels*, pick a category, done. The panel shows the reel's thumbnail.
- **Categories** — card grid with a thumbnail peek, SF Symbol icons and colors, search, edit, delete, multi-select and move.
- **Native reel player** — full-screen vertical paging, autoplay, looping, Instagram-style.
- **Fast loading** — resolved video links are cached on disk until they expire, the working lookup route is remembered per reel, and a category is prefetched when you open it.
- **In-app Instagram sign-in** — some reels only expose their video to a signed-in session. You sign in on Instagram's own web page inside the app; the app never sees or types your password.
- **Link cleanup** — `/reels/`, `/user/reel/`, `/share/` and `/p/` links are normalized and de-duplicated by shortcode.

## How it works

| Piece | Role |
|---|---|
| `ReelOrganizer/` | The app: home, category grid, player, Instagram sign-in web view |
| `ShareExtension/` | The share-sheet panel |
| `Shared/` | Models, JSON store, link normalization, page parsing (used by both targets) |
| `project.yml` | [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; the `.xcodeproj` is generated from it |

The app and the extension exchange data through an App Group (`library.json` plus cached thumbnails).

Video URLs are read from Instagram's **public** reel and embed pages, plus the full reel page using your own in-app web session. The app does **not** use Instagram's private API.

## Requirements

- Xcode 16+, iOS 17+ device (or simulator)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- An Apple Developer team. App Groups are unreliable on free personal teams, and free installs expire after 7 days.

## Build and run

1. Edit `project.yml` and set your own values:
   - `DEVELOPMENT_TEAM` — your team ID
   - the bundle ID and App Group ID (`dev.reelorganizer…` / `group.dev.reelorganizer.shared`) to something unique to you. The App Group string is also referenced in the code and entitlements, so search the repo for it.
2. Generate the project and open it:
   ```bash
   xcodegen generate
   open ReelOrganizer.xcodeproj
   ```
3. Pick your iPhone and press Run. Allow the developer under *Settings → General → VPN & Device Management* the first time.
4. In Instagram open a reel → *Share* → scroll the app row → *More* → enable **Reels**.
5. Open the app, tap the account menu and sign in to Instagram so every reel can play.

Command-line install:

```bash
xcodebuild -project ReelOrganizer.xcodeproj -scheme ReelOrganizer -configuration Debug \
  -destination 'id=<YOUR_DEVICE_UDID>' -derivedDataPath build/device -allowProvisioningUpdates build
xcrun devicectl device install app --device <YOUR_DEVICE_UDID> \
  build/device/Build/Products/Debug-iphoneos/ReelOrganizer.app
```

## Debugging

- Launch with `-debugOverlay` to show each player page's reel code, state and loaded video.
- `Documents/diagnostics.log` in the app container records lookups (paths and cookie names only, never secrets).

## Limitations

- Depends on Instagram's page structure, which can change without notice.
- Some reels only play when signed in.
- The app icon imitates Instagram's logo, so the app would not pass App Store review.

## License

No license has been chosen yet; all rights reserved by default.
