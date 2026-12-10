# Cleanup latency candidate — 2026-09-22

This delta preserves the existing mobile WIP, selected provider/model, cleanup prompt, acceptance rules, personal vocabulary behavior and macOS insertion protections. The release commit contains only this task; unrelated in-progress changes remain in the main working copy.

## Changes

- iPhone cleanup owns one monotonic budget (4 seconds by default) from preparation through normalization. Hint construction and request bodies are computed once. A provider compatibility retry after HTTP 400 receives the remaining budget. Background cleanup makes one attempt for 503, 429 and network timeouts: this keeps the already-visible transcript responsive, but a transient outage may leave that segment unrefined. It does not restart a fresh timeout or automatically retry a busy provider. An isolated 503 regression test asserts exactly one request. Parent cancellation and timeout return promptly without waiting for an uncooperative worker; canceled work cannot publish success or start the fallback. Fast failures may still run the existing on-device homophone models, within the remaining budget and their existing 1.8-second cap.
- Keyboard correction tasks are owned per segment and session. Ending a session cancels all correction tasks; canceling a segment cancels only that segment. Valid same-session segments can finish independently. Starting a new app dictation invalidates prior corrections even when the new text happens to match the old text.
- Both vocabulary selectors build a per-query exact-substring set at Character boundaries. Canonical equivalence and grapheme boundaries match the previous `String.contains` search. Every term is still scored and the existing sort, top-50-per-pack, fair merge and hint limits remain unchanged. Unusual terms over 40 Characters, or queries over 1,024 Characters / 64 KiB, use the original exact search. No persistent cache can become stale when selected packs change.
- macOS cloud cleanup reuses an ephemeral URLSession with a separate redirect-blocking delegate. Cookies, credentials storage and response caching remain disabled; authorization remains per request. There is no new warmup request or network traffic while cleanup is disabled.
- The local formatter concurrently drains stdout/stderr and feeds stdin off the cooperative executor. Parent cancellation returns promptly, sends TERM, escalates to KILL after 300 ms if needed, and reaps the child. Tests inject a minimal environment and synthetic executable; production keeps the existing runtime discovery, warm MLX service and output behavior. ASR is unchanged.

## Executed checks

All commands ran in the isolated candidate worktree, without app launch, microphone, real keys, provider calls or user stores.

| Check | Result | Log relative to worktree |
| --- | --- | --- |
| `swift test --filter UTUVOTypeAppTests` | exit 0; 65 tests, 0 failures | `.build/cleanup-evidence/macos-app-tests.log` |
| `swift build -c release` | exit 0 | `.build/cleanup-evidence/macos-release.log` |
| `swift test` in `.build/ios-cleanup-fixture` | exit 0; 8 tests, 0 failures | `.build/ios-cleanup-fixture/ios-fixture.log` |
| Manager fresh iOS 27 simulator: CleanupLatencyTests, CleanupVocabularyLatencyTests, SmartCleanupTests, HomophoneCorrectorTests | 18 tests PASS | task `ios-tests.log` / xcresult |
| `git diff --check` | exit 0 | terminal result |

The iOS fixture compiles unchanged production `SmartCleanup.swift`, `HomophoneCorrector.swift` and `VocabularyCatalog.swift`, with injected configuration, hints, transport, normalization and log closures. Unused live dependencies are fail-fast stubs; FoundationModels is compiled but never invoked. This is a macOS-hosted Swift fixture, not an iPhone platform or device pass. The manager subsequently verified 18 targeted tests on a fresh, account-free iOS 27 simulator. Independent Claude Opus 5 review passed; release checks also run on the clean commit candidate.

Deterministic tests cover slow preprocessing, HTTP 400 then a slow resend, uncooperative response, parent cancellation, suppressed late logs/fallback, exhausted budgets, bounded fallback, valid multiple segments, canceled generation reuse, Unicode/canonical/emoji/ZWJ/CRLF/CJK matching, oversized-query fallback, disabled packs, personal priority, station filtering and a high-scoring term at the end of the pack. macOS synthetic process tests cover large stderr/stdout, exact output preservation and a child ignoring TERM; URLProtocol tests cover session reuse and independent per-request authorization. Existing safe-insertion tests remain in the 65-test gate.

## Evidence and limits

Manager measurements of the optimized production macOS source against all 408,036 public terms showed the 480-Character synthetic query dropping from 11.85–12.25 seconds to 0.195–0.231 seconds. The 47-Character query dropped from 1.18–1.20 seconds to 0.169–0.203 seconds; the 19-Character query dropped from 0.494–0.498 seconds to 0.134–0.178 seconds. English remained approximately 61–65 ms. All four output hashes matched the macOS baseline exactly. Evidence: task artifacts `vocabulary-before.json` and `vocabulary-macos-after.json`. iOS production source measured 0.196–0.232 seconds for the long query, compared with 11.154 seconds for its own baseline; all four same-platform output hashes matched. Its existing personal-key inclusion differs from macOS and is preserved. These desktop-hosted measurements isolate vocabulary selection, not device or cloud latency.

The currently configured Mac uses a local formatter, so URLSession reuse does not explain its current delay. The manager separately found obsolete installed runtime paths and owns that installation repair. Existing local model cold-start/kernel warmup remains outside this delta; no new daemon or speculative warmup was added. Cancellation kills/reaps the formatter wrapper; it does not tear down the existing persistent MLX server or promise to preempt an already submitted server inference. Oversized vocabulary queries deliberately retain the old, potentially slower algorithm for exact compatibility. Uncooperative injected work can finish internally after its deadline, but cannot publish, log a late success or extend the user's wait.

No measured cloud latency or physical-device end-to-end performance improvement is claimed. The repository report covers implementation and isolated verification; local delivery receipts record installation and notarization separately.
