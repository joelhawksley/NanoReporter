# NanoReporter
Unofficial watch-only SwiftUI app for submitting problem reports to Louisville, CO. It is not affiliated with or endorsed by the City of Louisville. Requires watchOS 10 or later.

Pick a report type, capture your GPS location, verify the address, and add details with the watch's text input. The app starts with 26 bundled types and refreshes the list using the city's read-only metadata. Reports don't include photo attachments.

Each report requires your first and last name, a 10-digit phone number, and an email address. Add them once under **Contact** and edit them there anytime. They're stored only in this Watch's Keychain (unlocked, this device only), not in the saved-report file. The app sends them with every report in the city's `pocfirstname`, `poclastname`, `pocphone`, and `pocemail` fields. Reports are submitted with `publicview` set to `Yes`, and the city's public layer accepts anonymous queries on those contact fields, so treat them as publicly visible.

You must be within 10 statute miles (straight-line) of Louisville City Hall, 749 Main St (39.977585, −105.132562, from the ArcGIS World Geocoder). The report's location always comes from your Watch's GPS. Starting a report and every submission or retry require a new GPS fix no more than 30 seconds old, accurate to 100 m, and inside that radius. Reports outside the radius are rejected and never saved; a saved draft found outside it is discarded without sending.

Review your report before tapping **Submit Report** to send it to the city. A successful submission shows the city's object ID. If the watch is offline or the city explicitly rejects the report, it's saved for manual retry. If delivery can't be confirmed, the app blocks retry to avoid duplicates.

Run `xcodegen generate` and open `NanoReporter.xcodeproj` to build the app. To build for a physical watch, select your own signing team in Xcode. Run `xcrun swift test` with a current Xcode toolchain for the core tests, which do not contact the city.

Run `bin/screenshot` with Xcode, XcodeGen, `jq`, and a 49 mm Apple Watch Ultra simulator to refresh [`docs/screenshot.png`](docs/screenshot.png). The `-NanoScreenshotMode` launch argument opens the review screen with fictional data, no network access from the app, and submission disabled.

With [`gh-signoff`](https://github.com/basecamp/gh-signoff) installed, push your commit, then run `bin/ci` on your Mac. It runs the core tests locally and signs off on the commit only if they pass.

The [watch app icon](WatchApp/Assets.xcassets/AppIcon.appiconset/Icon.png) is original artwork depicting a location pin with report lines.

Released under the [MIT License](LICENSE).
