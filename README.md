<p align="center">
  <img src="docs/icon.png" width="160" alt="Arkiver icon: a film strip with a play button and a download arrow">
</p>

<h1 align="center">Arkiver</h1>

<p align="center">A short-video organizer for iPhone</p>

Share a video from Instagram, TikTok, YouTube, Facebook or X to the app, drop it into a category you made, and later watch your saved videos in a full-screen, swipeable player. Each app gets its own tab.

> **Personal project.** It is not affiliated with or endorsed by Instagram, Meta, TikTok, YouTube, Google or X, and it is not meant for the App Store. Use it for your own saved videos only.

## Screenshots

| Home | Category | Player | Add link |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/home.jpg" width="200" alt="Home screen: category cards with thumbnail previews and the Instagram, TikTok, Facebook and X tabs"> | <img src="docs/screenshots/category.jpg" width="200" alt="A category's saved reels as a thumbnail grid"> | <img src="docs/screenshots/player.jpg" width="200" alt="Full-screen player with caption, category and side buttons"> | <img src="docs/screenshots/add-link.jpg" width="200" alt="Add link screen detecting a TikTok link and warning that it is already saved"> |
| One tab per app, categories with a peek at their latest reels | Everything saved in a category | Full-screen, swipeable player | Each link goes to its app's tab, and duplicates are caught |

## Features

- **One tab per app:** Instagram, TikTok, YouTube, Facebook and X, shown as logos. Categories are shared; each tab shows only its app's videos.
- **Share-sheet extension:** in any of the five apps tap *Share → Arkiver* and pick a category. The app is recognized from the link, and the video lands in its tab.
- **Categories:** a card grid with a thumbnail peek, SF Symbol icons and colors, search, edit, delete, multi-select and move.
- **Player:** full-screen vertical paging. Instagram and TikTok videos play natively with autoplay and looping; Facebook and X videos play full screen through each app's embed player, and X text posts show as a card.
- **YouTube:** saved videos are listed as full-width rows (thumbnail, title, channel). Tapping one opens it in the YouTube app.
- **Fast loading:** resolved video links are cached on disk until they expire, the working lookup route is remembered per reel, and a category is prefetched when you open it.
- **In-app Instagram sign-in:** some reels only expose their video to a signed-in session. You sign in on Instagram's own web page inside the app, and the app never handles your password.
- **No duplicates:** every link shape of a post (`/reels/` vs `/p/`, `twitter.com` vs `x.com`, `youtu.be/…` vs `youtube.com/watch?v=…`, `m.tiktok.com/v/…`, short `vm.tiktok.com` / `fb.watch` / `/share/` links) is matched to one saved copy. Saving a post again shows a duplicate notice and, if you picked another category, moves it instead of copying it.

## App icon

| Light mode | Dark mode | Tinted |
|:---:|:---:|:---:|
| <img src="Arkiver/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="120" alt="Arkiver icon for light mode"> | <img src="Arkiver/Assets.xcassets/AppIcon.appiconset/AppIcon-Dark.png" width="120" alt="Arkiver icon for dark mode"> | <img src="Arkiver/Assets.xcassets/AppIcon.appiconset/AppIcon-Tinted.png" width="120" alt="Arkiver icon for the tinted home screen"> |

The tinted version is grayscale on black; iOS colors it with the tint chosen on the home screen.

## How it works

| Piece | Role |
|---|---|
| `Arkiver/` | The app: home, category grid, player, Instagram sign-in web view |
| `ShareExtension/` | The share-sheet panel |
| `Shared/` | Models, JSON store, link normalization, page parsing (used by both targets) |
| `project.yml` | [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; the `.xcodeproj` is generated from it |

The app and the extension exchange data through an App Group (`library.json` plus cached thumbnails).

Video URLs are read from Instagram's **public** reel and embed pages, plus the full reel page using your own in-app web session. The app does not use Instagram's private API.

## Requirements

- Xcode with an iOS 17 SDK or newer, and an iOS 17+ device or simulator
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- An Apple Developer team. App Groups are unreliable on free personal teams, and free installs expire after 7 days.

## Build and run

1. Edit `project.yml` and set your own values:
   - `DEVELOPMENT_TEAM`: your team ID
   - the bundle ID and App Group ID (`dev.reelorganizer…` and `group.dev.reelorganizer.shared`) to something unique to you. The App Group string also appears in the code and entitlements, so search the repo for it.
2. Generate the project and open it:
   ```bash
   xcodegen generate
   open Arkiver.xcodeproj
   ```
3. Pick your iPhone and press Run. Allow the developer under *Settings → General → VPN & Device Management* the first time.
4. In Instagram open a reel → *Share* → scroll the app row → *More* → enable **Arkiver**.
5. Open the app, tap the account menu and sign in to Instagram so every reel can play.

Command-line install:

```bash
xcodebuild -project Arkiver.xcodeproj -scheme Arkiver -configuration Debug \
  -destination 'id=<YOUR_DEVICE_UDID>' -derivedDataPath build/device -allowProvisioningUpdates build
xcrun devicectl device install app --device <YOUR_DEVICE_UDID> \
  build/device/Build/Products/Debug-iphoneos/Arkiver.app
```

## Debugging

- Launch with `-debugOverlay` to show each player page's reel code, state and loaded video.
- `Documents/diagnostics.log` in the app container records lookups (paths and cookie names only, never secrets).

## Limitations

- Depends on Instagram's page structure, which can change without notice.
- Some reels only play when signed in.
- Depends on TikTok's video page structure: TikTok videos play from the video address on that public page.
- Facebook and X videos play through those apps' embed players, which may refuse a video (embedding turned off) or wait for a tap to start.
- Facebook often hides titles and thumbnails from signed-out requests, and X gives no thumbnail; those videos show the app's logo instead.
- App logos are from [Simple Icons](https://simpleicons.org) (CC0); the brands are trademarks of their owners.

## License

No license has been chosen yet; all rights reserved by default.
