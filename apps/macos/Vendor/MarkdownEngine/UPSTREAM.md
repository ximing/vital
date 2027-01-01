# Upstream Vendored Source: MarkdownEngine

- Repository: https://github.com/werk-42/swift-markdown-engine
- Commit: `0ea9f19` (main, 2026-12-30)
- License: Apache-2.0 (see `./LICENSE`)
- Scope: Core `Sources/MarkdownEngine` target only (zero external third-party dependencies).
- Local patches tracked in Vital:
  1. Chinese/CJK IME composition safety guard (upstream issue #244): keep smart-input helpers, auto-wrap, list continuation, and restyle passes away from active `NSTextInputClient` marked-text composition (`hasMarkedText()`).
  2. Clean Swift 5.9/6.0 build hygiene under strict compiler warnings.
