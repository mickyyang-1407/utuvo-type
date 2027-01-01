# UTUVO Type

[![CI](https://github.com/mickyyang-1407/utuvo-type/actions/workflows/ci.yml/badge.svg)](https://github.com/mickyyang-1407/utuvo-type/actions/workflows/ci.yml)

![UTUVO Type — Liquid Glass popover beside the brand mark](docs/assets/hero-readme.png)


> Fully-local, deterministic-first voice input for macOS, living in the menu bar.
> Cloud is used only if you explicitly pick a cloud provider and
> supply your own credentials.

🇬🇧 English (this file)｜[中文](README.md)

License: [MIT](LICENSE). The "UTUVO Type" name and logo are not covered by the
MIT license — please keep attribution.

## System requirements

| | Minimum | Recommended |
|---|---|---|
| Chip | **Apple silicon** (M1 or later) — the local engine runs on MLX | Intel Macs can only use cloud or built-in speech |
| macOS | 14 Sonoma | 26 or later for the Liquid Glass UI |
| Memory | **8 GB**: Fast Dictate (Qwen3-ASR 0.6B, ~1 GB resident) | **16 GB**: local editor for Smart/Edit (Qwen3-4B 4-bit, ~3 GB); a local 27B for Deep needs **48 GB+**, otherwise use cloud |
| Disk | 1.5 GB (ASR model + venv) | +3 GB local editor; +30 GB if you want the 27B |
| Other | Python 3.10+ (`xcode-select --install` or `brew install python@3.12`) | Network for the one-time engine install |

On first launch the app checks your hardware and suggests a path (Apple silicon with 8 GB+ = fully local; less memory = Fast only; Intel = cloud). One click to apply, changeable any time.

## Install from the DMG (no clone needed)

1. Download `UTUVO-Type-<version>-macOS-arm64.dmg` from [Releases](https://github.com/mickyyang-1407/utuvo-type/releases/latest) (Developer ID signed, notarized by Apple).
2. Drag it to Applications, launch, click the UTUVO Type menu bar icon → Settings → General → **Install Local Engine**.
   The model is **not inside the DMG**: the button creates a Python venv and downloads Qwen3-ASR 0.6B (~1.2 GB, one time, resumable)
   into `~/Library/Application Support/UTUVO Type/engine/`. Cloud mode works before that.
3. Grant Microphone and Accessibility when asked, then press ⌥Space to dictate.

**Mac 0.1.21 is available:** [Download the signed and notarized DMG](https://github.com/mickyyang-1407/utuvo-type/releases/download/v0.1.21/UTUVO-Type-0.1.21-macOS-arm64.dmg). This release adds compressed cloud audio uploads with multi-provider failover, switches the default to faster Gemini 3.5 Flash-Lite, upgrades Concise cleanup to v2 (with Faithful still keeping every word), and fixes duplicate months in date self-corrections as well as Taiwan Mandarin "啦 / 呀" self-corrections. In-app automatic updates are on: 0.1.13 and later download new versions in the background and install them when you quit the app; older versions need this one manual download.

## iPhone (App Store)

iPhone **0.3.18** is [free on the App Store](https://apps.apple.com/app/id6813380439), iOS 18 or later. The keyboard needs Full Access.
The App Store app offers: Zhuyin candidates as you type (abbreviations, tones optional), Pinyin, associated phrases, full-page candidates, an English suggestion bar, "say how to change it" on a selection, and long-press translate; punctuation follows meaning (questions end with ？, clear exclamations with ！, no full stop after the last sentence), and the keyboard's gear opens the app's settings.

### iOS source build: local and cloud modes (unreleased)

The following behavior belongs to this source branch and is not a claim about the currently released App Store build. Choose a mode under **Settings → Voice processing**:

| Mode | Recognition and polishing | On failure |
| --- | --- | --- |
| **Local · Privacy first** | Apple on-device recognition in the containing app's background audio session, followed by an available local polishing model; no audio or text uploads | Preserve the transcript if polishing is unavailable; report unavailable recognition explicitly |
| **Cloud · Accuracy first** | Explicitly selected ASR and text providers with your own keys; the two providers may differ | Use the private transcript and full local polishing when available; report failure if there is no local recognition fallback |

- **Polish before inserting once.** Save final output to history and distinguish model output from actual delivery in diagnostics.
- **Preserve existing text-only BYOK settings**, including Groq. Upgrading does not authorize audio uploads; existing text-only users explicitly enable cloud recognition in settings.
- **Respect the selected language variant and personal dictionary.** Taiwan Traditional Chinese uses Taiwan terminology and CJK/Latin spacing (`使用ChatGPT和iOS26` → `使用 ChatGPT 和 iOS26`). Explicit names, capitalization and internal spacing take precedence; URLs, email addresses and backtick-delimited code are protected.
- **Do not run Qwen in the background keyboard host.** It remains a foreground-app option. Apple Intelligence requires a supported device and available system model; unavailable polishing is not reported as model success.

See [iOS routing, screenshots and validation](docs/IOS-DICTATION-ROUTING.md) and the [Chinese iOS guide](docs/USER-GUIDE-iOS.md). Simulator checks do not establish live Groq latency or real-device background microphone reliability.

## Android

The current Google Play version is **0.3.22**. For a new installation, get UTUVO Type from [Google Play](https://play.google.com/store/apps/details?id=com.utuvo.type). It requires **Android 10 or later**. Open the app, allow microphone access, enable the UTUVO Type keyboard, then switch to it. Dictation uses your phone's speech service by default. You can add your own cloud recognition key in Settings.

**If you already installed the GitHub APK, keep it installed for now.** The [GitHub APK](https://github.com/mickyyang-1407/utuvo-type/releases/tag/android-v0.3.14) and Google Play build are signed with different keys, so Android cannot update one with the other. Before switching, go to **Settings → Personal Dictionary → Export Dictionary** and confirm that the file is saved outside the app, such as in Downloads. After installing from Play, use **Import Dictionary** on the same screen. Uninstalling clears local app data. The dictionary export only contains dictionary entries and does not transfer dictation history.

The keyboard matches the iPhone version: Zhuyin (abbreviations, tones optional), Pinyin, associated phrases, full-page candidates, an English suggestion bar, "say how to change it" on a selection, long-press translate and the language badge.

Build from source: `cd android && ./gradlew :app:assembleDebug` (JDK 21, Android SDK 36).

## Install from source (three steps)

Requires an Apple silicon Mac on macOS 14 or later and a Swift 6.0+ toolchain
(Xcode 16 or later; `Package.swift` uses `swift-tools-version: 6.0`). The Mac app
and its tests do not build on Linux or Windows.

```bash
git clone https://github.com/mickyyang-1407/utuvo-type.git && cd utuvo-type
./scripts/bootstrap-runtime.sh   # creates a Python venv, installs deps, downloads the ASR model (~1.2 GB, one time)
./scripts/build-app.sh           # builds and signs dist/UTUVO Type.app
open "dist/UTUVO Type.app"
```

> Signing: `build-app.sh` signs with a **Developer ID Application** certificate by
> default (so TCC grants survive rebuilds). No Apple developer cert? Build anyway
> with `UTUVO_TYPE_ALLOW_ADHOC=1 ./scripts/build-app.sh` — adhoc builds must be
> re-granted microphone/accessibility permission after each rebuild.

`bootstrap-runtime.sh` is idempotent: it checks each step before acting,
resumes interrupted model downloads, and prints a next-step command on every
failure. It never downloads anything without you running it.

## First run

1. Click the orange UTUVO Type icon in the menu bar. On first use the app asks
   for **Microphone** and **Accessibility** permission and opens the matching
   System Settings pane:
   - Microphone — needed only while recording; audio stays on this machine in
     fully-local mode.
   - Accessibility — needed to read selected text and paste results back at
     the cursor. The app never captures the screen.
   Each native prompt is attempted once; missing permissions stay visible as a
   card with a button to reopen the right pane.
2. Open Settings → General to set your transcribe shortcut / push-to-talk key,
   language, microphone and audio options.
3. Hold modifiers with your shortcut for instant translation slots, or record
   a new hotkey by clicking its field and pressing any key.

## Fully-local mode (default)

The default install is local-only: no account, no API key, no paid requests.

- ASR: `mlx-community/Qwen3-ASR-0.6B-6bit`, served by `runtime/utuvo-type-asr`
  from `.models/` (gitignored).
- Text cleanup: a deterministic normalizer handles punctuation, fillers,
  numbers/dates and dictionary terms without any model; Smart/Edit modes use a
  local Qwen3-4B editor only when needed.
- No network required after setup.

## Optional cloud

Every cloud service is an explicit opt-in that uses your own key; requests go
straight to the provider you choose, never to a UTUVO server.

- **Alibaba Bailian / DashScope** — speech recognition and text formatting.
  Key from the macOS Keychain (service `com.utuvo.type.bailian`) or
  `UTUVO_TYPE_BAILIAN_API_KEY` / `DASHSCOPE_API_KEY`.
- **Smart cleanup and Ask anything** — Google Gemini, Groq, Bailian, Anthropic
  Claude, or a custom OpenAI-compatible endpoint (HTTPS only, except
  loopback; URLs containing credentials are rejected). Keys are stored in the
  Keychain (service `com.utuvo.type.mac.smartcleanup`); Bailian reuses the key above.
- **Groq cloud recognition** — off by default. Uses the Groq key saved for
  Smart cleanup, or `UTUVO_TYPE_GROQ_API_KEY`.

Environment variables take precedence over the Keychain. Keys are never shown
in UI, logs, fixtures or git.

## Privacy & security notes

- In fully-local mode, audio never leaves the machine and there is no
  telemetry. See `PRIVACY.md` and `docs/SETUP.md`.
- Network connections that are not dictation: Mac 0.1.13 and later check the
  update feed (`https://mickyyang-1407.github.io/utuvo-type/appcast.xml`, via
  Sparkle) automatically by default, without sending a system profile; turn
  this off under Settings → General → Software Updates. In builds signed with
  the iCloud entitlement (the released DMG), the personal dictionary syncs with
  the iPhone app through iCloud key-value storage when you are signed in to iCloud.
- The CLI relay (running the app binary with an allow-listed flag, e.g.
  `"/Applications/UTUVO Type.app/Contents/MacOS/utuvo-type" --toggle-transcription`;
  also `--cancel`, `--toggle-post-process`, `--check-for-updates`) uses
  `DistributedNotificationCenter`, so any local process can trigger its
  allow-listed commands. This matches the threat model of similar tools' CLIs: a local
  attacker already has code execution, and recording is always announced by an
  overlay plus a sound cue. No further hardening is planned; disclosed here.

## Development

```bash
./scripts/verify-scaffold.sh    # fixtures, secret hygiene, swift build/test
./scripts/run-benchmark.sh      # 30-case deterministic benchmark
swift test                      # core and app unit tests (macOS only)
(cd android && ./gradlew :core:test)   # Android shared text core, runs on the JVM, no emulator
python3 runtime/tests/test_asr_server.py && python3 runtime/tests/test_editor_startup.py
python3 scripts/tests/test_vocabulary_catalog.py
python3 scripts/tests/test_make_zh_hans.py   # needs: pip install opencc-python-reimplemented
```

`verify-scaffold.sh` needs `swift` and `jq`. On Linux only the Android core and
Python tests run; the Swift, iOS and macOS parts need a Mac.

Layout: `Sources/UTUVOTypeCore` (pure core), `Sources/UTUVOTypeApp`
(AppKit/SwiftUI menu bar app), `Sources/UTUVOBench` (benchmark runner),
`Tests/UTUVOTypeCoreTests`. See `ARCHITECTURE.md` and `docs/SETUP.md`.

## License

[MIT](LICENSE). The UTUVO Type name, logo and branding are excluded; keep
attribution when redistributing. Bundled third-party code, data and models keep
their own licenses; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and the
`LICENSE`/`NOTICE.md` files under `ios/Packages/`.

## Acknowledgements

The settings layout takes cues from the open-source [Handy](https://github.com/cjpais/Handy). Local ASR uses the MLX build of [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-6bit).
