# VSLite Agent Panel Development Document

**Date:** 2026-12-10  
**Scope:** VSLite native Agent chat panel (`AgentPanel.swift`, `main.swift`, `SplitLayout.swift`, `build.sh`), `vslite-bridge` (`127.0.0.1:8820`), `voice-playback-queue` (`127.0.0.1:8810`) VSLite delivery, and shared agent policy (`agent-common.md`).

---

## 1. Architecture & Data Flow

```text
+-----------------------------------------------------------------------+
| VSLite.app (Swift / AppKit + WKWebView)                               |
|  - main.swift: AppDelegate, Edit menu, WorkspaceSessions.v2,          |
|    Multi-window (Shift+Cmd+N), Pane.stop(), Browser WebView fixes     |
|  - AgentPanel.swift: 4-block header (44px), native NSTextView         |
|    composer (ChatInputTextView), offline WKWebView bubble UI          |
+----------------------------+----------------------+-------------------+
                             | HTTP + WebSocket     ^
                             | (127.0.0.1:8820)     | WS push: snapshot,
                             v                      | message, agent_state
+-----------------------------------------------------------------------+
| vslite-bridge (Python / FastAPI + Uvicorn)                            |
|  - LaunchAgent: com.ashleytech.vslite-bridge                          |
|  - bridge_server.py: REST API, WS fan-out, media store, 5-day voice   |
|    TTL pruning, live telemetry & quota polling                        |
|  - vslite_reply.py: CLI helper for rich replies (MD/HTML/media)       |
+----------+-----------------+-------------------+----------------------+
           |                 |                   |
           | tmux send-keys  | JSONL watchers    | POST /api/voice
           v                 v                   ^
+--------------------+  +--------------------+  +-----------------------+
| tmux sessions      |  | Structured logs    |  | voice-playback-queue  |
| (a0-a4, c0-c4,     |  | - AGY transcript   |  | (127.0.0.1:8810)      |
|  e0-e4, g0-g4)     |  | - Codex rollout    |  | - speak.sh            |
|                    |  | - Grok chat_history|  | - --dest vslite|both  |
| * raw /cmd         |  |   (20s pane diff   |  | - Plays on Mac +      |
| * <vslite ...> XML |  |    fallback)       |  |   delivers to bridge  |
+--------------------+  +--------------------+  +-----------------------+

Note: /Users/shumkwan/clawd/telegram-codex/ is untouched.
```

---

## 2. Summary of 2026-12-10 Changes

### 2.1 VSLite App & Browser Fixes (`/Volumes/MyPassport/ai/vslite`)

- **`Sources/VSLite/main.swift`**
  - **Edit Menu:** Added standard `Undo` (`undo:`, `Cmd+Z`), `Redo` (`redo:`, `Shift+Cmd+Z`), `Cut` (`cut:`, `Cmd+X`), `Copy` (`copy:`, `Cmd+C`), `Paste` (`paste:`, `Cmd+V`), and `Select All` (`selectAll:`, `Cmd+A`) items.
  - **Browser Media Playback:** Set `config.mediaTypesRequiringUserActionForPlayback = []` on `WKWebViewConfiguration` so inline audio/video plays without extra user-gesture blocks.
  - **WebContent Crash Recovery:** Implemented `webViewWebContentProcessDidTerminate(_:)` to automatically reload the `WKWebView` if the WebContent process terminates.
  - **Pane Cleanup:** Added `Pane.stop()` to tear down pane resources (including `AgentPanel.stop()`) when closing panes or windows.
- **`Sources/VSLite/SplitLayout.swift`**
  - Exposed `equalizeChildren()` (changed from `private func` to `func`) for layout equalization across split panes.
- **`build.sh` & `Resources/avatars/`**
  - Updated `build.sh` to `rm -f "$app/MacOS/VSLite"` before `cp "$products/VSLite" "$app/MacOS/VSLite"` so rebuilding never overwrites a mapped/running binary in place.
  - Bundled `Resources/avatars/` (`fiona.jpeg`, `ivy.jpeg`, `java.jpeg`, `karoline.jpeg`, `sheh.jpeg`) into `VSLite.app/Contents/Resources/avatars/`.

### 2.2 Multi-Window Support (`Sources/VSLite/main.swift`)

- Added `Window -> New Window` (`Shift+Cmd+N`).
- Migrated session persistence key to `WorkspaceSessions.v2` to support saving/restoring multiple windows.
- Implemented `windowWillClose(_:)` to clean up all panes (`Pane.stop()`) in the closed window and persist remaining sessions.

### 2.3 `AgentPanel.swift` Native Chat UI

- **Single-Row 4-Block Header (`headerH = 44`):**
  1. **Agent Selector (`popup`):** Lists agents with `18x18` circular avatars (`circularThumb(_:size:)`). Online/offline selection supports switching or starting providers.
  2. **Status (`statusLabel`):** Live state indicator with tooltip; collapses to dot-only when pane width is tight.
  3. **Model, Effort & Actions (`modelEffortPopup`):** Pull-down menu populated from `/api/catalog` with Model choices, Effort choices, and Actions submenu.
  4. **Quota (`quotaButton`) + Toggles:** Clickable `5h · 7d` quota button (color-coded with detailed tooltip, click-to-refresh via `/api/agents/{agent_id}/quota/refresh`), plus Think toggle (`thinkButton` calling `window.vsSetThinking(...)`) and Reload (`Cmd+R`).
- **Chat Bubbles & In-Place Turn Lifecycle:**
  - Telegram/WhatsApp-style left/right bubbles.
  - Single assistant bubble per turn updated in place (`Thinking` / `Running` / `Streaming` -> `Final`), with collapsible thinking/tool step log.
- **Rich Offline Rendering & Media:**
  - Offline Markdown renderer with code copy buttons and sandboxed `vslite-html` `<iframe>` cards.
  - Inline image lightbox and inline HTML5 video player.
  - Minimal click-to-play voice bubble (`▶` / `❚❚` button + `<audio preload="metadata">`).
- **Resizable Bubbles & Auto-Scroll:**
  - Right-edge drag handle (`.rz`) on non-user bubbles allows resizing width from `180px` up to full chat width; double-clicking `.rz` toggles full width.
  - Auto-scrolls to bottom on `snapshot` hydration and across async image/video/iframe resize events.
- **Native AppKit Composer (`ChatInputTextView`):**
  - Supports `Cmd+X/C/V/Z`, `Ctrl+V` (`event.keyCode == 9` or `"v"`), and drag-and-drop (`performDragOperation(_:)`).
  - Handles image-only clipboard sources (such as Shottr) via `validateUserInterfaceItem(_:)` + `hasPasteableMedia(_:)` + `NSImage` / PNG fallback in `extractMedia(from:)`.
  - Pasted/dropped media renders as removable thumbnail preview chips without auto-sending.

### 2.4 `vslite-bridge` (`/Users/shumkwan/clawd/vslite-bridge/`)

> Note: `/Users/shumkwan/clawd/vslite-bridge` is a standalone local service directory (not a git repository).

- **Files:** `bridge_server.py`, `vslite_reply.py`, `run.sh`, `com.ashleytech.vslite-bridge.plist`, `test_bridge.py`.
- **Service:** FastAPI + Uvicorn listening on `127.0.0.1:8820`, managed by LaunchAgent `com.ashleytech.vslite-bridge`.
- **HTTP & WebSocket APIs:**
  - `GET /health`, `GET /api/agents`, `GET /api/catalog`
  - `GET /api/agents/{agent_id}/messages`, `POST /api/agents/{agent_id}/clear`
  - `POST /api/agents/{agent_id}/send`, `POST /api/agents/{agent_id}/stream`, `POST /api/agents/{agent_id}/reply`
  - `POST /api/voice`, `GET /media/{filename}`
  - `POST /api/agents/{agent_id}/control`, `POST /api/agents/{agent_id}/quota/refresh`
  - `WS /ws/agents/{agent_id}`
- **Structured Watchers & Slash Command Passthrough:**
  - `process_agy_turn`, `process_codex_turn`, and `process_grok_turn` watch AGY `transcript.jsonl`, Codex rollout `.jsonl`, and Grok `chat_history.jsonl` respectively; `process_pane_turn` acts as a 20s pane-diff fallback.
  - Single-line `/command` inputs sent to `/api/agents/{agent_id}/send` are passed raw to tmux without the `<vslite ...>` XML wrapper, return an immediate `✓ Sent` done bubble, and trigger telemetry refresh.
- **Media & Quota:**
  - Voice file pruning runs with `VOICE_TTL_SECONDS` defaulting to 5 days (`VSLITE_VOICE_TTL_DAYS=5`).
  - Live telemetry & quota polling (`refresh_telemetry`, `codex_rate_limits`, `parse_usage`, `parse_footer`).

### 2.5 `voice-playback-queue` & Shared Policy

- **`/Users/shumkwan/clawd/voice-playback-queue`:**
  - Updated `speak.sh`, `voice_playback_client.py`, and `voice_playback_service.py` to support `--dest vslite` and `--dest both` (`vslite_send_audio` posting to `http://127.0.0.1:8820/api/voice`), alongside `test_vslite_delivery.py`.
- **`/Users/shumkwan/clawd/shared/data/agent-policy/agent-common.md`:**
  - Added the `## VSLite Native Chat（Simon 2026-12-10）` section defining `<vslite ...>` message routing (do not reply to Telegram), `vslite-html` / `vslite_reply.py` rich output, and `speak.sh ... --dest vslite|both` voice delivery.

### 2.6 Memory Footprint Comparison

- **Before (3x Telegram Web tabs/views):** ~1.44 GB
- **After (VSLite native AgentPanel + `vslite-bridge`):** ~208 MB total

---

## 3. Verification & Known Untested Areas

### Verified
- **`/Volumes/MyPassport/ai/vslite`:** `build.sh` (`swift build -c release --product VSLite`, strip, resource/avatar copy, `codesign --force --sign - VSLite.app`) succeeded.
- **`/Users/shumkwan/clawd/vslite-bridge`:** `test_bridge.py` unit tests passed (`15/15` tests OK).
- **`/Users/shumkwan/clawd/voice-playback-queue`:** `unittest discover` passed (`24` tests across `5` test files, including `test_vslite_delivery.py`, OK).

### Known Untested / Unverified at Runtime
- Live interactive GUI behavior in `VSLite.app` after the latest `AgentPanel.swift` and `main.swift` edits (single-row 44px header layout at narrow/wide widths, Shottr image-only clipboard paste, drag-and-drop chip preview, bubble `.rz` drag/double-click resize, `Shift+Cmd+N` multi-window restore, inline lightbox/video/voice playback, and async scroll-to-bottom).
- Live end-to-end slash-command execution and quota refresh against running `tmux` agent sessions inside `VSLite.app`.
