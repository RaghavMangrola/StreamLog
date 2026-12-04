# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

```bash
# Build the package
swift build

# Run tests
swift test

# Run a single test
swift test --filter StreamLogTests/testLogEntryEncodingMatchesSpecKeys
```

## Architecture

StreamLog is a Swift package that wraps `os.Logger` and streams logs over the network to a listener (TUI or CLI) for real-time visibility during development.

### Connection Model

TUI advertises, apps connect:
1. Listener advertises `_fieldlog._tcp` via Bonjour
2. iOS app browses for the service on launch
3. App connects via TCP and streams JSON lines

### Core Components

- **StreamLog.swift** - Public configuration API and singleton core. Manages Bonjour browsing and TCP connection lifecycle. All streaming code wrapped in `#if DEBUG`.

- **StreamLogger.swift** - Drop-in replacement for `os.Logger`. Writes to both OSLog and the network stream (in debug builds only).

- **BonjourBrowser.swift** - Uses `NWBrowser` to discover `_fieldlog._tcp` services on the local network.

- **TCPStreamer.swift** - Manages `NWConnection` for sending log entries as JSON lines (newline-delimited JSON).

- **LogEntry.swift** - Codable model for log entries with JSON key mapping (`ts` for timestamp, `deviceId` for device identifier).

### Concurrency Notes

- Swift 6 language mode. `StreamLogCore`, `TCPStreamer` and `BonjourBrowser` are `@MainActor`; Network.framework callbacks are delivered on `.main` and entered with `MainActor.assumeIsolated`.
- `StreamLogger` (any thread) reads config from the lock-protected `StreamLogConfigurationStore` and hands entries to `LogPipeline` (an `AsyncStream`), which the core drains on the main actor in order.
- Pure helpers (`PendingLogBuffer`, `LineBuffer`, `connectionStateAction`) hold the testable logic.
- `STREAMLOG_INTEGRATION=1 swift test` runs an end-to-end Bonjour/TCP test.

### Wire Format

Each log entry is JSON followed by newline:
```json
{"ts":1704825600.123,"subsystem":"com.app","category":"network","level":"info","file":"API.swift","line":42,"function":"fetch()","message":"Request completed","device":"iPhone","deviceId":"a1b2"}
```

### Release Behavior

All streaming code is compiled out via `#if DEBUG`. In release builds:
- `StreamLog.configure()` only sets the OSLog subsystem
- No Bonjour browsing or TCP connections
- Only `os.Logger` calls remain
