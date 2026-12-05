# Changelog

## 0.5.0
- OSLog messages are now `privacy: .public`; previously Console.app showed `<private>` outside the debugger.
- Treat a connection stuck in `.waiting` as failed and add a connect timeout (5s, 2s for cached-endpoint retries) so reconnects can't stall.
- Returning to the foreground no longer tears down a healthy connection; it sends a ping instead.
- Log entries are handed to the main actor through a single `AsyncStream`, guaranteeing order and removing a per-log `Task`.
- Configuration is lock-protected, fixing a data race between `configure` and logging threads.
- Bonjour browse failures restart with backoff (2s up to 30s) and report, once, a service type missing from `NSBonjourServices` (`NoAuth`) or denied Local Network permission.
- Socket backpressure: at most 500 in-flight sends; overflow goes to the pending buffer.
- `StreamLogger` is `Sendable`; call-site file names use `#fileID` (no absolute paths in binaries).
- `.error` maps to OSLog `.error` instead of `.fault`.
- Swift 6 language mode (swift-tools-version 6.0). `StreamLog.configure` is now `@MainActor`.
- Unit tests for buffering, line parsing and connection-state handling, plus an opt-in integration test.

## 0.4.0
- Migrate heartbeat/reconnect control to Swift concurrency (`Task` + `@MainActor`) for safer isolation.

## 0.3.0
- Cache recent unsent logs and flush on reconnect.

## 0.2.0
- Add heartbeat ping/pong support with cached-endpoint reconnects.

## 0.1.0
- Initial StreamLog release.
