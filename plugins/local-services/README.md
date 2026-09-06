# Local Services DMS Plugin

![DMS Local Services Preview](./preview.webp)

A DankMaterialShell plugin that passively discovers locally listening TCP services (ports 1000-9999) and surfaces them in your DankBar. Development servers appear automatically with their site favicon; anything else is one pin away.

No wrappers, no environment variables, no changed launch commands. Servers are found as you launch them.
![DMS](https://img.shields.io/badge/DMS-%3E%3D1.5-blue) ![Compositor](https://img.shields.io/badge/compositor-any-purple)

## Features

### Automatic dev server detection

Recognized development servers surface on the DankBar automatically, each showing its live favicon:

- **JS/TS**: Vite, Vitest, webpack, esbuild, Turbopack, Next.js, Nuxt/Nitro, Astro, SvelteKit, SolidStart, Vinxi, Expo, Create React App, Remix, Angular, vue-cli, Quasar, Farm, Rspack, Parcel, Snowpack, WMR, Preact, Ladle, Storybook, Gatsby, Docusaurus, Eleventy, live-server, Browsersync, json-server, tsx watch, ts-node-dev, nodemon, Bun, Deno
- **Python**: Django (`manage.py runserver`), Uvicorn `--reload`, Flask, FastAPI dev
- **Ruby**: Rails, Puma, Rackup, Webrick, Middleman
- **PHP**: Laravel (`artisan serve`), Symfony server, `php -S`
- **Rust**: cargo run/watch, Trunk
- **Go**: `go run`, Air
- **.NET**: dotnet watch/run
- **Elixir**: Mix phx.server
- **Static/other**: Hugo, Jekyll, mkdocs, Hexo

Production-build preview servers (vite preview, nuxt preview, next start, serve dist, tunnels) are classified as PREVIEW; infrastructure (Postgres, Redis, nginx, CUPS, KDE Connect, wayvnc, and friends) as SERVICE.

### Favicon discovery

For each active service the plugin probes, in order:

1. Served HTML `<link rel="icon">`
2. `/favicon.ico` and `/apple-touch-icon.png`

Icons are normalized (ICO containers are unwrapped or converted so no white canvas shows), cached per-server under the plugin state directory, and automatically re-fetched when a different process takes over a port. Failed probes retry after a 60s backoff, so a dev server that was still compiling on first contact picks up its icon automatically.

### Dev-origin logos

In the popup, DEV services show the logo of the terminal or editor they were launched from (Zed, VS Code, Ghostty, kitty, Alacritty, WezTerm, foot, Konsole, and more). Detection walks the process parent chain and resolves the app's freedesktop icon; when nothing detectable is found (tmux, nohup), a generic code glyph is shown instead.

### Bar behavior

- Dev servers: automatic, favicon-only pills.
- Exact watches: always visible, dimmed with a sleep badge when offline.
- Range watches (e.g. `3000-3099`): active members only, hidden when none.
- Everything sorted by port, deduplicated across watch types.

### Popup

Clicking the bar pill opens a popup listing every discovered service:

- Identity first (project directory or command), port below
- Classification chip only when a category is actually known
- Click a row to expand full technical details: pid, process, working directory, command, confidence, classification evidence
- Pin/unpin inline; add exact or range watches at the bottom

## Install

```bash
git clone https://github.com/NyllRE/dms-local-services.git ~/.config/DankMaterialShell/plugins/localServices
```

Then in DMS: Settings → Plugins → Scan for Plugins → enable **Local Services** → add it to your DankBar widgets.

Requires DMS >= 1.5 and `iproute2` (`ss`), which is present on virtually every Linux system.

## Configuration

All configuration lives in the plugin settings page:

| Setting | Purpose |
|---|---|
| Exact port watches | Ports always shown on the bar, even offline |
| Range watches | Port ranges whose active members appear on the bar |
| Ignored ports | Ports hidden from discovery entirely |
| Port labels | Custom display names per port |
| Icon overrides | Material icon name per port |
| Refresh interval | Scan frequency in seconds (2-60) |
| Favicon lookup | Toggle best-effort favicon fetching |

## Privacy and safety

- Discovery is read-only: parses `ss` output and `/proc/<pid>` metadata, capped at 200 records.
- HTTP probes go to `127.0.0.1` only, GET-only, 2s timeout, 256KB cap.
- Project files (e.g. `package.json`) are never executed, only parsed where needed.
- No data leaves your machine.

## Permissions

`settings_read`, `settings_write`, `process`, `network` (localhost-only favicon probes).

## Compositors

Developed and tested on niri. Should work on any compositor DMS supports (Hyprland, etc.) since the plugin uses only standard DMS APIs; reports from other compositors welcome.

## Known limitations

- Classification relies on process command lines; dev servers launched through opaque wrappers may show as UNKNOWN (they can still be pinned manually).
- Listeners owned by other users or kernel sockets have limited metadata.
- Favicon rendering of exotic ICO variants falls back to the generic icon if conversion fails.

## License

MIT
