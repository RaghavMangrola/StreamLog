# StreamLog

A Swift package that mirrors `os.Logger` while streaming debug logs over the network to a listener (TUI/CLI) that advertises `_fieldlog._tcp` via Bonjour.

## Usage

```swift
import StreamLog

// Once at launch, on the main thread (App init / AppDelegate).
StreamLog.configure(
    subsystem: Bundle.main.bundleIdentifier ?? "com.app",
    serviceType: "_fieldlog._tcp"
)

// Safe as a global/static `let`, callable from any thread.
let log = StreamLogger(category: "network")
log.info("Request started")
```

In release builds, streaming is compiled out and only `os.Logger` is used.

## Required Info.plist keys (iOS 14+)

Without these, Bonjour discovery fails silently and nothing streams. StreamLog logs a
`[StreamLog]` warning to the Xcode console when local network access is denied.

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>Streams debug logs to a log viewer on your local network.</string>
<key>NSBonjourServices</key>
<array>
    <string>_fieldlog._tcp</string>
</array>
```

If you pass a custom `serviceType`, list that instead.

## Notes

- Messages are logged to OSLog with `privacy: .public` so they are readable in Console.app. Don't log secrets.
- `UIDevice.current.name` is generic ("iPhone") on iOS 16+; pass `deviceName:` to tell devices apart.

## Development

```bash
swift build
swift test
STREAMLOG_INTEGRATION=1 swift test   # also runs the Bonjour/TCP end-to-end test
```
