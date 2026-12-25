# Changelog (audichuang fork)

Fork-only changes. Upstream history lives in CHANGELOG.md.

## Fork sync gate

`make fork-gate` (`Scripts/fork_sync_gate.sh`) is the one fail-fast check for upstream syncs and fork pushes. Each stage prints `PASS`/`FAIL` with its elapsed time; logs go to `~/Library/Caches/codexbar-gate/gate-<stage>.log`.

- Default (about 2 min warm): conflict markers, identity `--check` and README/signing/release-workflow guards, footprint budget, parser hash + xcodegen + localization + widget project sources, version, lint (no rule worse than the base tag plus `fork/lint-allowance.tsv`), `swift build`, fork-scoped `swift test`.
- `--quick`: same as default. `--ios`: also run CodexBarMobileTests. `--full`: also the whole Mac `swift test` and iOS tests (before a release).
- `--baseline <dir>`: Mac/iOS runs pass when no failing test is outside `<dir>/baseline-{mac,ios}-fail.txt`; without it they need zero failures.
- Pass flags through make: `make fork-gate ARGS='--ios --baseline ~/Library/Caches/codexbar-gate'`.
- `Scripts/fork/swift_scratch.sh` runs swift with the shared scratch path (`CODEXBAR_SWIFT_SCRATCH` overrides it).

## Unreleased

- Synced to the upstream 0.88.3.1 / Mobile 3.8.0 release (iPhone app 3.9.0): Proton Lumo, several WorkBuddy accounts, Czech, and compressed Codex sessions in costs, plus upstream v0.88.2–v0.88.3 fixes. The Codex cost cache rebuilds once after the update.
- Synced to the upstream 0.88.1.1 / Mobile 3.7.1 release (iPhone app 3.8.0): Meshy, Higgsfield and Google AI Ultra providers, plus upstream v0.88.0–v0.88.1 fixes. The Codex cost cache rebuilds once after the update.
- Synced to the upstream 0.87.0.2 / Mobile 3.7.0 release (iPhone app 3.7.1): months of subscription utilization history with one bar per actual reset, plus fixes for a first-launch crash and stalled iCloud refreshes.
- Synced to the upstream 0.87.0.1 / Mobile 3.6.0 release (iPhone app 3.7.0), replacing the fork's own v0.87.0 merge base with upstream's.
- Synced to the upstream 0.85.0.2 / Mobile 3.6.0 release, retaining the fork’s account and widget presentation.

### Changed

- Synced to steipete v0.85.0 on top of the o1xhack mobile 3.3.0 base (`0.85.0.1-mobile.3.3.0`). o1xhack's own Codex pricing-model helper now also keeps native Ultrafast rows on their own model, matching upstream.

### Added

- Two iPhone-style Mac desktop widgets: **CodexBar Overview** (big per-provider usage figures; medium and large add Today / 30-day cost and the highest usage) and **CodexBar Quota** (one provider's weekly and session windows as segmented meters). Their gallery previews show sample data instead of an empty tile.
- Mac menu cards take a terminal look: segmented block meters with a clock tick for elapsed time, monospaced type, a provider initial avatar with a `[name]` title, and a pace glyph (on track / burning fast / running out) that also tints the pace phrase. Compact account rows use a small segmented meter.
- Provider Quota and Account Quotas widgets say whether a window lasts: "Out 14:05", "Used up", or a check mark. Covers the 5-hour session, which the Quota Pace forecast does not.
- Account Quotas ranks accounts by who runs out first (before truncating to the rows that fit) and suggests the emptiest account that lasts.
- Provider Quota on the Lock Screen: rectangular, circular and inline.

### Changed

- These widgets show the age of the data they display ("6 min ago", orange past an hour), and countdowns move between reloads.
- Account Quotas: aligned columns across rows, and the small size names the time it runs out.

### Fixed

- macOS kept showing the old widget list after a fork release: the widget extension's build number now includes `FORK_PATCH` (for example `177.1.4`), so the system reloads the widgets each release.

- "just now" had no translation.

## 0.82.0.1 - audi.2

### Fixed

- iCloud fleet: a Mac without local Claude credentials no longer hides the remote Claude account whose email matches its Codex login (upstream fix pending PR).

## 0.82.0.1 - audi.1

### Fixed

- iCloud fleet: explicitly send stalled Mac snapshot saves with rate-limited retries and persistent diagnostics.
- iCloud fleet: clear the send kick backoff deadline after a successful push, so a later stall is not held back by a stale kick backoff.
