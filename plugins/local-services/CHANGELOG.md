# Changelog

All notable changes to the Local Services plugin are documented here.
Format loosely follows [Keep a Changelog](https://keepachangelog.com); versions follow semver.

## [0.2.0] - 2026-08-24

### Added

- Dev servers classified as DEV now show the logo of the terminal or editor
  that launched them in the popup badge (detected by walking the process
  parent chain and resolving the app's freedesktop icon; falls back to a
  generic code glyph when undetectable, e.g. inside tmux).
- New `scripts/dev-origin.sh`: bounded, read-only origin detection honoring
  `$XDG_DATA_DIRS` with a Nix store package fallback for icon resolution.

### Fixed

- Favicon fetches never retried after a failed first attempt: the in-flight
  port marker was not released on completion, permanently blocking re-queues.
  A dev server that was still compiling during the first probe kept no icon
  until restart. Failed fetches now retry after a 60s backoff.

### Changed

- Popup pin control is icon-only: outline pin when unpinned, filled pin in
  accent color when pinned.
- DEV badge is borderless and larger when an app logo is available.

## [0.1.0] - Initial release

- Passive discovery of locally listening TCP services on ports 1000-9999.
- Automatic surfacing of recognized development servers as favicon pills on
  the DankBar; other services one pin away.
- Exact port watches stay visible offline (dimmed); range watches show active
  members only.
- Identity-first popup: project title, port subtitle, classification chip,
  technical details, pinning never gated by classification.
- Settings for watched ports/ranges, ignored ports, labels, icon overrides,
  refresh policy, favicon fetching toggle.
