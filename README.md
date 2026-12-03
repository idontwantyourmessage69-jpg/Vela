# Vela

One iOS app with two modes, picked on launch:

- **Watch**: browse and watch videos with ads and popups blocked *(step 3)*
- **Listen**: a music player for local files and streamed search results *(step 2+)*

Built for sideloading with **SideStore**. There's no Mac involved: GitHub Actions builds the unsigned IPA and SideStore signs it on the phone.

## How a build happens

1. Push to `main` (or run **Actions → Build IPA → Run workflow**).
2. A macOS runner generates the Xcode project from `project.yml` (XcodeGen), compiles it unsigned, and zips `Vela.ipa`.
3. The IPA is attached to the rolling **`latest`** release:
   `https://github.com/<owner>/<repo>/releases/download/latest/Vela.ipa`
4. On the iPhone, download that file in Safari, then **Share → SideStore** (or open SideStore → My Apps → **+** and pick the file).

The build number on the launcher screen matches the Actions run number, so you can tell which build is installed.

## Layout

| Path | What |
|---|---|
| `Sources/` | Swift / SwiftUI code |
| `Resources/Info.plist` | App metadata (background audio and Files-app sharing are on) |
| `Resources/Assets.xcassets` | App icon and launch colour |
| `project.yml` | XcodeGen spec (the `.xcodeproj` is generated, never committed) |
| `tools/make-icon.ps1` | Redraws the app icon on Windows |
| `.github/workflows/build.yml` | The IPA build |

## SideStore limits (free Apple ID)

- Refresh at least every 7 days.
- 3 active sideloaded apps, and SideStore counts as one.
