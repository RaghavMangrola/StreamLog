# Changelog

## 0.4.0
- Migrate heartbeat/reconnect control to Swift concurrency (`Task` + `@MainActor`) for safer isolation.

## 0.3.0
- Cache recent unsent logs and flush on reconnect.

## 0.2.0
- Add heartbeat ping/pong support with cached-endpoint reconnects.

## 0.1.0
- Initial StreamLog release.
