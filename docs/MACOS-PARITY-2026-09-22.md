# macOS parity candidate — 2026-09-22

## Implementation

- Six catalog packages, 408,036 terms, all opt-in. One SwiftPM resource bundle references the existing vocabulary data; bundle files match the original datasets byte-for-byte. Metadata is loaded by the dictionary card itself, with State publication. Full terms/search/cleanup ranking run outside MainActor. Personal output spellings have priority, cleanup hints cap at 200, ASR hints at 50. A small explicitly traced mobile AI/name lexicon provides Gemini/ChatGPT/Claude Code/Perplexity English targets; academic catalog seeds are predominantly Chinese.
- Cleanup configuration is an immutable snapshot, independent of ASR backend. Gemini/Groq/Bailian/custom are opt-in; Keychain is accessed only by production credential paths. Custom endpoints require HTTPS or explicit loopback HTTP and cannot embed credentials. The actual URLSession task delegate refuses every redirect before a second request. Tests inject transports, never real credentials/network. Default cleanup logging stores no transcript.
- A one-shot continuation race imposes a four-second total budget including key lookup, term selection, request and response parsing. Cancellation propagates to work; non-cooperative late work cannot resume the caller or apply text. There is one request, no retry extending the budget. Output must pass the original shape guard, quantity/name checks and assistant-response rejection. Existing Traditional Chinese is preserved; no unverified character replacement map is used.
- Eligible Smart Dictate (explicit Chinese/English, no translation, auto-submit off) captures destination before microphone/ASR work. Auto detect and other languages keep the existing one-shot formatter; a shared language predicate gates routing and cleanup requests. Production AX holds the actual AXUIElement and PID, collapsed UTF-16 range, and two bounded 32-unit anchors. First insertion is direct to that captured field. Replacement compares actual CF identity, foreground PID, role, caret, exact inserted span and both anchors, then changes only that span. Focus, value, selection and user-input events invalidate permanently. Edit/deep/translation/auto-submit keep their existing one-shot path. History changes only following confirmed delivery/replacement. Starting another session or cancelling invalidates even after processing becomes idle.
- Normal menu-bar startup invokes dictionary sync. A protocol-backed cloud store lets two isolated preference stores exercise the actual production merge. No schema change and no pack-toggle sync.

## Isolation and verification commands

App tests inject unique suites and owned unique child storage directories. Teardown validates an ownership token and never deletes the supplied parent. Preview/QA dispatch precedes normal AppDelegate construction; the normal hotkey, microphone, cloud and credential paths are not entered. Preview permits local pack/provider controls, disables sidebar and external/keychain actions, and can scroll. QA uses an explicit host PID and synthetic transport; it never uses the clipboard.

```sh
swift test --filter 'UTUVOTypeAppTests|NormalizerTests|LatinNameFixerTests|DictionarySyncTests|HygieneTests'
swift build -c release --product utuvo-type
.build/release/utuvo-type --preview-settings dictionary
.build/release/utuvo-type --preview-settings cleanup
.build/release/utuvo-type --ax-qa HOST_PID --insert '合成測試文字' --replacement '合成測試文字。' --delay-ms 2000
```

QA stdout reports `capture`, `inserted`, `applied`/`refused`, and `finished`. `--trailing-space` exercises preserved trailing whitespace. Delays beyond four seconds exercise timeout. Commands that open UI are manager-owned; the owner-writer does not run them. `scripts/build-app.sh` copies `UTUVOType_UTUVOTypeApp.bundle` into app Resources; the manager ran its signing/packaging path in the isolated worktree, with strict signature verification exit 0; no public release or notarization is claimed. For isolated packaging copy the executable and resource bundle into a separate fixture app.

## Results and remaining limits

- App tests revision 2: exit 0, 50 tests / 0 failures; `.build/macos-parity-app-tests-r2.log`.
- First release build: exit 0; `.build/macos-parity-release.log`.
- Pre-review selected tests: exit 0, App 52 / Core 64, total 116 tests / 0 failures; `.build/macos-parity-final-tests-r2.log`. The first combined run failed only because a synthetic URL literal matched the existing hygiene email scanner; the fixture now constructs its user/password via URLComponents while retaining the same rejection assertion.
- Pre-review release: `swift build -c release --product utuvo-type`, exit 0; `.build/macos-parity-final-release.log`. Existing SnapshotMode CGWindowListCreateImage deprecation warning remains.
- Review repair release: `swift build -c release --product utuvo-type`, exit 0 (29.04 seconds); `.build/macos-parity-review-repair-release.log`.
- Review repair affected tests: `swift test --filter UTUVOTypeAppTests`, exit 0, 55 tests / 0 failures; `.build/macos-parity-review-repair-app-tests.log`. All unsupported/auto languages exercise the actual formatter branch using an isolated injected runner; failed initial capture/insertion retains a copyable result and cannot fall through to legacy delivery.
- `git diff --check`: exit 0. The selected Core Hygiene suite includes the source-tree credential-shape scan and passed. No existing Core implementation, iOS/Android file, dependency, version or vocabulary dataset was changed.
- Manager verified the previous packaged candidate with eight real synthetic AppKit-host cases (exact replacement/UTF-16 caret, focus/edit/timeout refusal), observed the custom provider key card and vocabulary UI, and checked resources/signature/isolation. Evidence: task `ax-host-packaged-final.json`, `packaged-final-verification.json`, and `RUN.md`; signed binary SHA256 `8cf5ae74b88559a135963d74164946d04872d667c7ec65d698da711a9c04be13` (pre-sign `c938e14fffc29098c0ad49b4a84f00ba0e50589b47cf5570bbfee115d0768e8b`). These checks precede the language-routing repair; manager will rerun the new binary. Physical Escape GUI timing remains inconclusive.
- Review round 1 identified the unsupported-language routing bug and overly broad first-insertion wording. Both are addressed in the repair. Safe refusal remains intentional: an uncertain initial target produces a copyable last result, without a blind clipboard fallback. Tests exercise the actual one-shot branch for every unsupported language and failed capture/insertion. Independent round 2 review remains pending.
- A previously established full Core-suite Zhuyin footprint allocation/order failure is baseline behavior; it is not repaired here. Only directly affected Core tests are rerun.
- Real iCloud account/device end-to-end behavior and live provider calls are unverified. Writer checks used no app installation, signing identity, provisioning profile, network request or user data. Manager packaging evidence records embedded provisioning and strict signature verification; real account/device E2E is still unverified.

AX is not an atomic compare-and-swap API. During the 80 ms acknowledgement of our own initial insertion, its own AX value/selection notifications are drained while input/focus invalidation remains active; bounded text/anchor verification runs again afterward. An external program that mutates and restores identical content entirely within that window may not be distinguishable from our own notifications. Final AX select/write calls are adjacent and have no await, but still cross a process boundary. Compatibility is deliberately narrow; unsupported or uncertain destinations retain the first delivered text, or a copyable result if even initial delivery cannot be proved. Native NSTextView verification does not imply browser/Electron/secure-field compatibility. No universal race-free claim is made.

## Manager final acceptance

- Independent Claude Opus5 review round2: PASS. F1 compatibility wording, F2 unsupported-language legacy routing and F3 current-binary evidence closed. Review snapshot155 protected paths unchanged before/after; executable source frozen.
- Latest App55/55 and final selected Core64/64 passed, exit0. Release build and local Developer ID package passed; deep strict signature, existing iCloud profile and all six resource hashes verified. No notarization or installation.
- Final packaged native AppKit host8/8 passed, exact signed executable SHA256 `0089e2a76886435cbd3893a93eac1bf3e326001ddd2cdc7483b683d88335938d`; pre-sign `9c83a3bb7d1c1ae0e944033f61f3c705054275c67fa32e0b9191fcd634d1e5c5`. Evidence: `ax-host-packaged-round2.json`, `packaged-round2-verification.json`, `macos-parity-core-final.log`, `review-claude-yh-round-2b.log` in the external task evidence directory.
- Final CUA preview confirmed supported-field/copy fallback and Chinese/English/auto-language disclosure before opt-in. Custom key card, six vocabulary toggles and full-table search were also inspected. Fixture storage removed; real preferences, existing app and mobile WIP unchanged.
- Nonblocking F4: when initial delivery is refused, output is available only as the last result, not added to delivered history. Copy it before the next dictation. Real provider requests, two-device iCloud E2E and browser/Electron compatibility remain unverified.
