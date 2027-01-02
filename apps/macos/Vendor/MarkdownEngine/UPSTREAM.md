# Upstream Vendored Source: MarkdownEngine

- Repository: https://github.com/werk-42/swift-markdown-engine
- Commit: `0ea9f19` (main, 2026-12-30)
- License: Apache-2.0 (see `./LICENSE`)
- Scope: Core `Sources/MarkdownEngine` target only (zero external third-party dependencies).
- Local patches tracked in Vital:
  1. Chinese/CJK IME composition hardening (upstream issue #244): keep smart-input helpers, auto-wrap, list continuation, `⌘↵` key equivalent, and restyle passes away from active `NSTextInputClient` marked-text composition; sync `unmarkText()` commits via `didChangeText()`; clear stale `pendingEditedRange` on IME entry/cancel; defer and replay `rawSourceMode`/image/wiki-link updates once IME exits.
  2. Synchronous SwiftUI `$text` binding writeback in `textDidChange` and `dismantleNSView` flush (eliminates A→B→A divergence and last-keystroke loss on teardown).
  3. `.fitsContent` geometry fixes: end-of-document caret reveal + `textContainerOrigin` offset in `propagateCaretRevealToEnclosingScroller`, live-resize height recalculation during deferred table updates, and post-image-load intrinsic height invalidation.
  4. `configuration.didSet` observer deduplication (`ListStyle: Equatable`, `MarkdownEditorBus: Equatable`, guarded appearance/extension-registry updates).
  5. Standard Markdown link routing & theming: preserve relative `/...` paths and explicit schemes (`mailto:`, `vital://`, etc.), route all clicked links through `onLinkClick` when supplied, and apply `theme.link` via `linkTextAttributes` (including appearance changes).
  6. Public `MarkdownEngineCaches.clearAll()` to purge table, metadata, theme-key, tokenizer, block-parser, heading-width, directive-glyph, and embedded-image caches plus `MarkdownEngineDrop-*` temp artifacts; bounded `NSCache` in `EmbeddedImageCache`.
  7. Writing Tools teardown hygiene: cancel deferred node-switch timers and remove undo observers on non-parked dismantle and coordinator `deinit`; clear undo stack on same-document external text reload.
  8. Formatting & input ergonomics: toggle-off support for `applyHeading`/`applyList`, UTF-16 `.length` selection ranges in `ContextMenu.swift`, first-responder focus & `applyInsertTextRequest` bus action, `ListStyle.typedArrowsEnabled`, `handleBlockAutoWrap` non-empty selection guard, and CommonMark image title stripping in `styleImageLinks`.
  9. Clean Swift 5.9/6.0 build hygiene under strict compiler warnings.
  10. Hot-path rendering & SwiftUI update performance: lazy `NSGraphicsContext` creation and zero-copy `ts.mutableString` in `MarkdownTextLayoutFragment` and caret/hanging-caret workarounds, early-return in `fixPhantomTrailingCaret`, cached `ExtensionRegistry` on `MarkdownEditorConfiguration`, and guarded AppKit writes in `NativeTextViewWrapper.updateNSView`.
  11. Copy/paste security hardening: strict URL scheme sanitization in `MarkdownHTMLRenderer` and `HTMLToMarkdownConverter`, CSS/HTML attribute sanitization in `BuiltinDirectives`, pure-AppKit `DocumentAST` → RTF serialization in `MarkdownPasteboardWriter` (no WebKit HTML importer on `⌘C`), depth-capped/memoized DOM traversal in `HTMLToMarkdownConverter`, symlink/regular-file/2 MB-bounded file URL paste reading, and zero-IO/zero-decode menu validation in `validateUserInterfaceItem`.
