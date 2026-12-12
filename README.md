<p align="center">
  <img src="docs/images/banner.svg" alt="Pumperly for iOS" width="100%">
</p>

<h1 align="center">Pumperly for iOS</h1>

<p align="center">
  <a href="https://github.com/GeiserX/pumperly-ios/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/GeiserX/pumperly-ios/ci.yml?style=flat-square&label=CI" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/GeiserX/pumperly-ios?style=flat-square" alt="License"></a>
</p>

Pumperly for iOS is the iPhone app for [Pumperly](https://pumperly.com), the open-source fuel and EV route planner that finds the cheapest place to refuel along your route. It shows the web app in a native SwiftUI shell and adds what a phone can do better than a tab: a "Cheapest nearby" widget for the Home Screen, the Lock Screen and the Apple Watch, Siri and Shortcuts, and an offline memory of the stations around you. The first builds go to TestFlight, then to the App Store.

<p align="center">
  <img src="docs/images/screenshot-route.png" alt="Route planner in the app" width="240">
  <img src="docs/images/widget-medium.png" alt="Cheapest nearby widget, medium" width="300">
  <img src="docs/images/widget-small.png" alt="Cheapest nearby widget, small" width="150">
</p>

## Features

- The full Pumperly route planner, with fuel and EV prices along the route, from the live site.
- A "Cheapest nearby" widget in small and medium sizes: the cheapest of the 50 nearest stations within 10 km for your fuel, refreshed about hourly. Prices in different currencies are never ranked against each other. Chargers are listed nearest first, with their price per kWh and fees when known. Tapping a station opens its page in the app.
- One native setting, your fuel, asked once on first launch. The map, the widgets, Siri and the watch all use it, and changing it in any of them changes it everywhere. Reach it from the map, the widget or by holding the app icon.
- Siri, Shortcuts and Spotlight: ask for the cheapest fuel near you, change your fuel, or go back to Pumperly, without opening a screen first.
- Lock Screen widgets in the circular, rectangular and inline sizes, with the cheapest price around you.
- An Apple Watch app with the three cheapest stations nearby, plus complications for the watch face. It uses the same fuel as the iPhone.
- Works offline: the app and the widgets show the last known stations nearby for your fuel, with the time they were fetched, for up to 24 hours. A position older than two hours is shown as your last known area, never as "near you".
- CarPlay support is in the code and switched on once Apple grants the fueling entitlement.
- Native location: the site and the widget share one iOS permission, and only pumperly.com pages can read it.
- Only `https://pumperly.com` loads inside the app; every other link opens in Safari or the app that owns it.
- Universal links: pumperly.com links open in the app once it is installed.
- Offline, certificate and page error screens with retry, pull to refresh, a progress bar and dark mode that follows the system.
- English and Spanish.

<p align="center">
  <img src="docs/images/screenshot-settings.png" alt="Fuel setting" width="240">
  <img src="docs/images/screenshot-offline.png" alt="Offline screen" width="240">
</p>

## Quick start

You need Xcode 16 or newer and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml` and is not committed.

```bash
brew install xcodegen
xcodegen generate
open Pumperly.xcodeproj
```

Run the `Pumperly` scheme on an iPhone simulator. This runs the unit and UI tests on the newest installed iPhone simulator, as CI does on every pull request:

```bash
xcodebuild test -project Pumperly.xcodeproj -scheme Pumperly \
  -destination "platform=iOS Simulator,id=$(scripts/pick-simulator.sh)" -parallel-testing-enabled NO
```

## Release

`project.yml` holds the version (`MARKETING_VERSION`) and the build number (`CURRENT_PROJECT_VERSION`); bump the build number for every upload. Pushing a tag `vX.Y.Z` that matches the version runs `.github/workflows/release.yml`, which archives with manual signing and uploads the build to TestFlight. It needs these repository secrets:

| Secret | Contents |
|---|---|
| `APPSTORE_ISSUER_ID` | App Store Connect API issuer id |
| `APPSTORE_KEY_ID` | App Store Connect API key id |
| `APPSTORE_PRIVATE_KEY` | The key's `.p8` file, as text |
| `DIST_CERTIFICATE_P12` | Apple Distribution certificate and private key, `.p12` in base64 |
| `DIST_CERTIFICATE_PASSWORD` | Password of that `.p12` |
| `PROFILE_APP` | App Store profile "Pumperly App Store" for `com.pumperly.app`, base64 |
| `PROFILE_WIDGET` | App Store profile "Pumperly Widget App Store" for `com.pumperly.app.widget`, base64 |
| `PROFILE_WATCH_APP` | App Store profile "Pumperly Watch App Store" for `com.pumperly.app.watchkitapp`, base64 |
| `PROFILE_WATCH_WIDGET` | App Store profile "Pumperly Watch Widget App Store" for `com.pumperly.app.watchkitapp.widget`, base64 |

All four profiles need the App Group `group.com.pumperly.app`; the app's profile also needs Associated Domains.

## Related projects

[Pumperly](https://github.com/GeiserX/Pumperly) (the web app), [Pumperly for Android](https://github.com/GeiserX/Pumperly-android), [pumperly-mcp](https://github.com/GeiserX/pumperly-mcp), [pumperly-ha](https://github.com/GeiserX/pumperly-ha).

## Useful tools & discounts

More from the same author:

- **[CashPilot](https://github.com/GeiserX/CashPilot)** — another project by the same author: a self-hosted dashboard that puts idle homelab hardware to work.
- More tools and discounts across GeiserX projects: **[geiserx.github.io/referrals](https://geiserx.github.io/referrals/)**.

<sub>Some links above may be affiliate links — if you use them, the author may earn a small commission at no extra cost to you, which helps keep this project maintained. Direct support: [GitHub Sponsors](https://github.com/sponsors/geiserx) · [Buy Me a Coffee](https://www.buymeacoffee.com/geiser).</sub>

## License

[GPL-3.0-only](LICENSE)
