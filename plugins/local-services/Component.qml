import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    // ---- Settings (user-facing, via PluginSettings/pluginData) ----
    // exactWatches: "3000,5173"  rangeWatches: "3000-3099,8000-8099"
    // ignoredPorts: "9050"  labels/iconOverrides: JSON maps {"3000": "..."}
    readonly property var settingsExactWatches: parsePortList(pluginData.exactWatches ?? "")
    readonly property var settingsRangeWatches: parseRangeList(pluginData.rangeWatches ?? "")
    readonly property var settingsIgnoredPorts: parsePortList(pluginData.ignoredPorts ?? "")
    readonly property var settingsLabels: parseJsonMap(pluginData.labels ?? "")
    readonly property var settingsIconOverrides: parseJsonMap(pluginData.iconOverrides ?? "")
    readonly property int refreshSeconds: Math.max(2, parseInt(pluginData.refreshSeconds ?? 5) || 5)
    readonly property bool faviconsEnabled: (pluginData.showFavicons ?? true) === true

    // ---- Runtime state (discovery snapshot + favicon cache metadata) ----
    // Persisted via pluginService plugin state, never via settings.
    property var services: []            // discovered listeners, sorted by port
    property var faviconMeta: ({})       // port -> {path, source, fetchedAt, serverKey} (only on success)
    property var faviconFailures: ({})   // port -> last attempt timestamp (in-memory, not persisted)
    property var faviconQueue: []        // bounded FIFO of ports awaiting fetch
    property var devOriginMeta: ({})     // port -> {path, fetchedAt, serverKey} terminal/editor logo of a DEV server
    property var devOriginFailures: ({}) // port -> last attempt timestamp (in-memory, not persisted)
    property var devOriginQueue: []      // bounded FIFO of ports awaiting origin detection
    property string lastError: ""
    property real lastScanAt: 0

    readonly property string pluginDir: Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
    readonly property string discoverCmd: "bash"
    readonly property var discoverArgs: [pluginDir + "/scripts/discover.sh"]

    onSettingsExactWatchesChanged: persistSnapshot()
    onSettingsRangeWatchesChanged: persistSnapshot()

    Component.onCompleted: {
        const snap = pluginService.loadPluginState
            ? pluginService.loadPluginState(pluginId, "discoverySnapshot")
            : null
        if (snap && snap.services)
            services = snap.services
        const meta = pluginService.loadPluginState
            ? pluginService.loadPluginState(pluginId, "faviconMeta")
            : null
        if (meta && typeof meta === "object")
            faviconMeta = meta
        const origins = pluginService.loadPluginState
            ? pluginService.loadPluginState(pluginId, "devOriginMeta")
            : null
        if (origins && typeof origins === "object")
            devOriginMeta = origins
    }

    Timer {
        interval: root.refreshSeconds * 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.runDiscovery()
    }

    function runDiscovery() {
        discoveryProc.command = [discoverCmd].concat(discoverArgs)
        discoveryProc.running = true
    }

    Process {
        id: discoveryProc

        property string buffer: ""

        stdout: SplitParser {
            onRead: data => discoveryProc.buffer += data + "\n"
        }
        stderr: SplitParser {
            onRead: data => root.lastError = String(data).substring(0, 200)
        }
        onExited: (code, status) => {
            if (code === 0) {
                root.services = root.parseDiscoverOutput(discoveryProc.buffer)
                root.lastError = ""
                root.lastScanAt = Date.now()
                root.persistSnapshot()
                root.requestFavicons()
                root.requestDevOrigins()
            }
            discoveryProc.buffer = ""
        }
    }

    // ---- Parsing helpers ----

    function parseDiscoverOutput(text) {
        const out = []
        const lines = String(text).split("\n")
        for (let i = 0; i < lines.length; i++) {
            const f = lines[i].split("\t")
            if (f.length < 2)
                continue
            const port = parseInt(f[0])
            if (!isFinite(port))
                continue
            const svc = {
                "port": port,
                "address": f[1] || "",
                "pid": f[2] || "",
                "process": f[3] || "",
                "cwd": f[4] || "",
                "command": f[5] || ""
            }
            const cls = classify(svc)
            svc.classification = cls.name
            svc.confidence = cls.confidence
            svc.evidence = cls.evidence
            out.push(svc)
        }
        const rank = { "DEV": 0, "PREVIEW": 1, "SERVICE": 2, "UNKNOWN": 3 }
        out.sort(function(a, b) {
            const ra = rank[a.classification] ?? 3
            const rb = rank[b.classification] ?? 3
            if (ra !== rb)
                return ra - rb
            return a.port - b.port
        })
        return out
    }

    // Conservative classification: DEV, PREVIEW, SERVICE, UNKNOWN.
    // Never gates pinning; a port is observable, intent is inferred.
    function classify(svc) {
        const hay = ((svc.process || "") + " " + (svc.command || "") + " " + (svc.cwd || "")).toLowerCase()

        // JS/TS dev servers and bundlers. Bare tokens like "vite" also match
        // "vite.js", ".bin/vite", and "node .../vite dev".
        const jsDev = ["vite", "vitest", "webpack", "webpack-dev-server", "esbuild", "turbopack",
            "next dev", "next-router-worker", "nuxt", "nitro", "astro dev", "svelte-kit",
            "solid-start", "vinxi", "expo start", "react-scripts start", "remix vite:build",
            "angular", "ng serve", "vue-cli-service serve", "quasar dev", "farm", "rspack",
            "parcel", "snowpack", "wmr", "preact build", "ladle serve", "storybook",
            "gatsby develop", "docusaurus start", "eleventy --serve", "eleventy-dev-server",
            "live-server", "browser-sync start", "http-server -o", "json-server",
            "tsx watch", "ts-node-dev", "nodemon", "concurrently", "hmr"]

        // Non-JS framework dev servers.
        const otherDev = ["django-admin runserver", "manage.py runserver", "uvicorn --reload",
            "flask run", "fastapi dev", "fastapi run --dev", "starlette", "hugo server",
            "jekyll serve", "mkdocs serve", "hexo server", "php artisan serve", "artisan serve",
            "symfony server:start", "symfony console server", "rails server", "rails s ",
            "puma", "webrick", "rackup", "middleman server", "cargo run", "cargo watch",
            "trunk serve", "go run", "air -c", "dotnet watch", "dotnet run", "vite preview",
            "manage.py migrate", "python -m http.server", "python3 -m http.server",
            "php -s localhost", "php -S localhost", "jboss", "play run", "sbt run", "lein ring",
            "mix phx.server", "bun run dev", "bun --hot", "deno task dev", "deno run --watch"]

        // Preview/tunnel indicators: production builds served locally.
        const previewSignals = ["vite preview", "nuxt preview", "next start", "remix-serve",
            "serve dist", "serve build", "serve .output", "wrangler dev", "netlify dev",
            "ngrok", "cloudflared tunnel", "localtunnel", "bore local"]

        // Known infrastructure/background services.
        const serviceSignals = ["nginx", "apache", "httpd", "caddy", "postgres", "mysqld", "mariadb",
            "redis-server", "memcached", "mongod", "docker-proxy", "containerd", "sshd", "smbd",
            "minio", "grafana", "prometheus", "alertmanager", "vault", "consul", "etcd",
            "ollama", "clickhouse", "cockroach", "influxd", "keydb", "valkey", "rabbitmq",
            "beam.smp", "kafka", "zookeeper", "elasticsearch", "solr", "meilisearch",
            "typesense", "qdrant", "chroma", "lmstudio", "kdeconnectd", "wayvnc", "sunshine",
            "spotify", "cupsd", "dnsmasq", "systemd-resolve", "avahi-daemon"]

        // Personal/local tooling (classified as SERVICE, not dev servers).
        const toolSignals = ["hermes_cli.main gateway run", "hermes serve", "hermes dashboard",
            "t3 serve --tailscale-serve", "camofox"]
        for (let i = 0; i < previewSignals.length; i++)
            if (hay.indexOf(previewSignals[i]) >= 0)
                return { "name": "PREVIEW", "confidence": "high", "evidence": "command matched '" + previewSignals[i] + "'" }
        for (let i = 0; i < jsDev.length; i++)
            if (hay.indexOf(jsDev[i]) >= 0)
                return { "name": "DEV", "confidence": "high", "evidence": "command matched '" + jsDev[i] + "'" }
        for (let i = 0; i < otherDev.length; i++)
            if (hay.indexOf(otherDev[i]) >= 0)
                return { "name": "DEV", "confidence": "high", "evidence": "command matched '" + otherDev[i] + "'" }
        for (let i = 0; i < serviceSignals.length; i++)
            if (hay.indexOf(serviceSignals[i]) >= 0)
                return { "name": "SERVICE", "confidence": "medium", "evidence": "process matched '" + serviceSignals[i] + "'" }
        for (let i = 0; i < toolSignals.length; i++)
            if (hay.indexOf(toolSignals[i]) >= 0)
                return { "name": "SERVICE", "confidence": "high", "evidence": "command matched '" + toolSignals[i] + "'" }
        if (svc.process)
            return { "name": "UNKNOWN", "confidence": "low", "evidence": "listening process '" + svc.process + "' with no known signal" }
        return { "name": "UNKNOWN", "confidence": "low", "evidence": "no process metadata visible (listener owned by another user or kernel)" }
    }

    function parsePortList(text) {
        const out = []
        String(text || "").split(",").forEach(function(tok) {
            const p = parseInt(tok.trim())
            if (isFinite(p) && p >= 1 && p <= 65535 && out.indexOf(p) < 0)
                out.push(p)
        })
        out.sort(function(a, b) { return a - b })
        return out
    }

    function parseRangeList(text) {
        const out = []
        String(text || "").split(",").forEach(function(tok) {
            const m = tok.trim().match(/^(\d+)\s*-\s*(\d+)$/)
            if (m) {
                const lo = parseInt(m[1])
                const hi = parseInt(m[2])
                if (isFinite(lo) && isFinite(hi) && lo <= hi)
                    out.push({ "lo": lo, "hi": hi })
            }
        })
        return out
    }

    function parseJsonMap(text) {
        try {
            const v = JSON.parse(String(text || "{}"))
            return (v && typeof v === "object" && !Array.isArray(v)) ? v : {}
        } catch (e) {
            return {}
        }
    }

    function portInRange(port, range) {
        return port >= range.lo && port <= range.hi
    }

    function isIgnored(port) {
        return settingsIgnoredPorts.indexOf(port) >= 0
    }

    function visibleServices() {
        return services.filter(function(s) { return !isIgnored(s.port) })
    }

    // ---- Watch model for the bar: exact watches always shown (offline = dim),
    // range watches show active members only. Sorted by port. ----
    readonly property var barItems: {
        const items = []
        const seen = {}
        const vis = visibleServices()
        settingsExactWatches.forEach(function(port) {
            const svc = vis.find(function(s) { return s.port === port })
            items.push({ "port": port, "range": null, "active": !!svc, "service": svc || null,
                "label": settingsLabels[String(port)] ?? "", "icon": settingsIconOverrides[String(port)] ?? "" })
            seen[port] = true
        })
        // Dev servers surface automatically; they are what this widget is for.
        vis.forEach(function(s) {
            if (seen[s.port] || s.classification !== "DEV")
                return
            if (settingsIgnoredPorts.indexOf(s.port) >= 0)
                return
            items.push({ "port": s.port, "range": null, "active": true, "service": s,
                "label": settingsLabels[String(s.port)] ?? "", "icon": settingsIconOverrides[String(s.port)] ?? "" })
            seen[s.port] = true
        })
        settingsRangeWatches.forEach(function(range) {
            // Exact watches and auto-dev pins own their slots; exclude them from
            // range members so a port never shows twice on the bar.
            const members = vis.filter(function(s) {
                return portInRange(s.port, range) && !seen[s.port]
            })
            if (members.length === 0)
                return
            items.push({ "port": range.lo, "range": range, "active": true, "service": members[0],
                "memberCount": members.length,
                "label": settingsLabels[String(range.lo)] ?? "", "icon": settingsIconOverrides[String(range.lo)] ?? "" })
            members.forEach(function(s) { seen[s.port] = true })
        })
        items.sort(function(a, b) { return a.port - b.port })
        return items
    }

    // ---- Persistence: settings via pluginData (reactive), runtime snapshot
    // and favicon cache metadata via plugin state. ----
    function persistSnapshot() {
        if (!pluginService.savePluginState)
            return
        pluginService.savePluginState(pluginId, "discoverySnapshot", {
            "lastScanAt": lastScanAt,
            "services": services
        })
        pluginService.savePluginState(pluginId, "faviconMeta", faviconMeta)
        pluginService.savePluginState(pluginId, "devOriginMeta", devOriginMeta)
    }

    function setExactWatches(list) {
        pluginService.savePluginData(pluginId, "exactWatches", list.join(","))
    }

    function setRangeWatches(list) {
        pluginService.savePluginData(pluginId, "rangeWatches",
            list.map(function(r) { return r.lo + "-" + r.hi }).join(","))
    }

    function isExactWatched(port) {
        return settingsExactWatches.indexOf(port) >= 0
    }

    function toggleExactWatch(port) {
        const list = settingsExactWatches.slice()
        const idx = list.indexOf(port)
        if (idx >= 0)
            list.splice(idx, 1)
        else
            list.push(port)
        setExactWatches(list)
    }

    function toggleRangeWatch(lo, hi) {
        const list = settingsRangeWatches.slice()
        const idx = list.findIndex(function(r) { return r.lo === lo && r.hi === hi })
        if (idx >= 0)
            list.splice(idx, 1)
        else
            list.push({ "lo": lo, "hi": hi })
        setRangeWatches(list)
    }

    function rangeWatchedFor(port) {
        return settingsRangeWatches.find(function(r) { return portInRange(port, r) }) || null
    }

    function setLabel(port, label) {
        const m = Object.assign({}, settingsLabels)
        if (label)
            m[String(port)] = label
        else
            delete m[String(port)]
        pluginService.savePluginData(pluginId, "labels", JSON.stringify(m))
    }

    function setIconOverride(port, icon) {
        const m = Object.assign({}, settingsIconOverrides)
        if (icon)
            m[String(port)] = icon
        else
            delete m[String(port)]
        pluginService.savePluginData(pluginId, "iconOverrides", JSON.stringify(m))
    }

    // ---- Favicon: best-effort, bounded, cache files under plugin state dir.
    // Only metadata (path/source/timestamp) is persisted in plugin state, and
    // only after a successful fetch. Failures are tracked in-memory and
    // retried no more often than once per minute. Fetches run one at a time
    // through a bounded FIFO so concurrent scans cannot clobber the process. ----
    // Short human identity for the collapsed row: prefer the project directory
    // name; if the process just lives in home (or has no cwd), fall back to the
    // core command ("t3 serve", "kdeconnectd") without paths or flags.
    function shortIdentity(svc) {
        if (!svc)
            return ""
        const cwd = svc.cwd || ""
        if (cwd && cwd !== "/home/nyll" && cwd !== "/root" && cwd !== "/") {
            const parts = cwd.split("/").filter(function(x) { return x !== "" })
            if (parts.length > 0)
                return parts[parts.length - 1]
        }
        const cmd = svc.command || svc.process || ""
        if (!cmd)
            return "port " + svc.port
        const tokens = cmd.split(" ").filter(function(x) { return x !== "" })
        let core = []
        for (let i = 0; i < tokens.length; i++) {
            const tok = tokens[i]
            if (tok.indexOf("-") === 0)
                break
            core.push(tok.split("/").pop())
            if (core.length >= 2)
                break
        }
        return core.length > 0 ? core.join(" ") : tokens[0].split("/").pop()
    }

    // Stable-ish identity of the process serving a port: pid + command head.
    // Used to detect that a different server replaced the old one on a port.
    function serverKeyFor(svc) {
        if (!svc)
            return ""
        return (svc.pid || "") + "|" + (svc.command || "").substring(0, 120)
    }

    readonly property int faviconRetryMs: 60000

    function requestFavicons() {
        if (!faviconsEnabled)
            return
        barItems.forEach(function(item) {
            // Active services only (watched or auto-surfaced dev servers);
            // offline exact watches keep the sleep icon.
            if (!item.active || !item.service)
                return
            const port = item.service.port
            const key = String(port)
            // Cache is per-server: when a different process takes over the
            // port (new pid or new command), refetch so the icon follows the
            // server actually running, not the first one seen on that port.
            const cached = faviconMeta[key]
            if (cached && cached.serverKey === serverKeyFor(item.service))
                return
            const lastTry = faviconFailures[key] ?? 0
            if (Date.now() - lastTry < faviconRetryMs)
                return
            if (faviconQueue.indexOf(port) < 0 && port !== faviconProc.port)
                faviconQueue.push(port)
        })
        if (faviconQueue.length > 16)
            faviconQueue = faviconQueue.slice(0, 16)
        pumpFaviconQueue()
    }

    function pumpFaviconQueue() {
        if (faviconProc.running || faviconQueue.length === 0)
            return
        const port = faviconQueue.shift()
        // getPluginStatePath returns the state FILE path, so derive the
        // directory from it instead of appending "/favicons" to the file path.
        const stateFile = pluginService.getPluginStatePath(pluginId)
        const cacheDir = stateFile.replace(/[^/]+$/, "") + "favicons"
        if (!cacheDir) {
            faviconFailures[String(port)] = Date.now()
            return
        }
        const outPath = cacheDir + "/port-" + port + ".img"
        faviconProc.port = port
        faviconProc.outPath = outPath
        const svc = visibleServices().find(function(s) { return s.port === port })
        faviconProc.serverKey = svc ? serverKeyFor(svc) : ""
        // Ensure the cache directory exists, then run the bounded fetch script.
        // bash -c arg mapping: $0=script $1=port $2=outPath.
        faviconProc.command = ["bash", "-c",
            "mkdir -p \"$(dirname \"$2\")\" && exec \"$0\" \"$1\" \"$2\"",
            pluginDir + "/scripts/fetch-favicon.sh", String(port), outPath]
        faviconProc.running = true
    }

    function faviconPathFor(port) {
        if (!faviconsEnabled)
            return ""
        const meta = faviconMeta[String(port)]
        return (meta && meta.path) ? meta.path : ""
    }

    // ---- Dev-origin logos: terminal/editor that launched a DEV server ----

    readonly property int devOriginRetryMs: 60000
    readonly property string devOriginScript: "scripts/dev-origin.sh"

    function requestDevOrigins() {
        visibleServices().forEach(function(svc) {
            if (svc.classification !== "DEV")
                return
            const key = String(svc.port)
            const cached = devOriginMeta[key]
            if (cached && cached.serverKey === serverKeyFor(svc))
                return
            const lastTry = devOriginFailures[key] ?? 0
            if (Date.now() - lastTry < devOriginRetryMs)
                return
            const pid = parseInt(svc.pid)
            if (!isFinite(pid) || pid <= 0)
                return
            if (devOriginQueue.indexOf(pid) < 0 && pid !== devOriginProc.targetPid)
                devOriginQueue.push(pid)
        })
        if (devOriginQueue.length > 16)
            devOriginQueue = devOriginQueue.slice(0, 16)
        pumpDevOriginQueue()
    }

    function pumpDevOriginQueue() {
        if (devOriginProc.running || devOriginQueue.length === 0)
            return
        const pid = devOriginQueue.shift()
        // Remember which port this attempt belongs to; the script only gets
        // the pid, so the mapping is kept on the process object.
        const svc = visibleServices().find(function(s) { return parseInt(s.pid) === pid })
        if (!svc) {
            pumpDevOriginQueue()
            return
        }
        devOriginProc.port = svc.port
        devOriginProc.targetPid = pid
        devOriginProc.serverKey = serverKeyFor(svc)
        devOriginProc.command = ["bash", pluginDir + "/" + devOriginScript, String(pid)]
        devOriginProc.running = true
    }

    Process {
        id: devOriginProc

        property int port: 0
        property int targetPid: 0
        property string serverKey: ""

        stdout: SplitParser {
            onRead: data => devOriginProc.buffer += data
        }

        property string buffer: ""

        onExited: (code, status) => {
            // Release the in-flight marker BEFORE pumping, same fix as the
            // favicon pipeline: without it a port can never be retried.
            const finishedPort = port
            const out = buffer
            buffer = ""
            port = 0
            targetPid = 0
            if (code === 0 && out.trim() !== "") {
                const iconPath = out.trim().split("\n")[0]
                const meta = Object.assign({}, root.devOriginMeta)
                meta[String(finishedPort)] = { "path": iconPath, "fetchedAt": Date.now(), "serverKey": serverKey }
                root.devOriginMeta = meta
                root.persistSnapshot()
            } else {
                devOriginFailures[String(finishedPort)] = Date.now()
            }
            root.pumpDevOriginQueue()
        }
    }

    function devOriginPathFor(port) {
        const meta = devOriginMeta[String(port)]
        return (meta && meta.path) ? meta.path : ""
    }

    Process {
        id: faviconProc

        property int port: 0
        property string outPath: ""
        property string serverKey: ""

        onExited: (code, status) => {
            // Release the in-flight marker BEFORE pumping the queue, so the
            // same port can be re-enqueued after its retry backoff expires.
            // Without this reset, port === faviconProc.port stays true forever
            // and a failed fetch never retries.
            const finishedPort = port
            port = 0
            if (code === 0 && outPath !== "") {
                const meta = Object.assign({}, root.faviconMeta)
                meta[String(finishedPort)] = { "path": outPath, "source": "http://127.0.0.1:" + finishedPort, "fetchedAt": Date.now(), "serverKey": serverKey }
                root.faviconMeta = meta
                root.persistSnapshot()
            } else {
                // Fetch failed: record only in-memory so we never render or
                // persist a favicon that is not actually available.
                const fails = Object.assign({}, root.faviconFailures)
                fails[String(port)] = Date.now()
                root.faviconFailures = fails
            }
            root.pumpFaviconQueue()
        }
    }

    // ---- Bar pills ----

    function iconForItem(item) {
        if (item.icon)
            return item.icon
        if (item.service && item.service.classification === "SERVICE")
            return "dns"
        return "lan"
    }

    function classColor(cls) {
        if (cls === "DEV")
            return Theme.primary
        if (cls === "PREVIEW")
            return Theme.tertiary
        if (cls === "SERVICE")
            return Theme.secondary
        return Theme.surfaceText
    }

    horizontalBarPill: Component {
        // Transparent content: BasePill (provided by DMS) already draws the
        // widget background, hover highlight, and handles clicks/popout.
        // A second opaque Rectangle here would double up and render as a
        // stadium-shaped pill inside the bar's own surface in frame mode.
        Item {
            readonly property var items: root.barItems

            // Fully dynamic width: collapse to zero when nothing to show,
            // grow/shrink with the item count, animated so discovery changes
            // don't snap.
            implicitWidth: items.length === 0 ? 0 : itemsRow.implicitWidth + Theme.spacingM * 2
            implicitHeight: root.widgetThickness

            Behavior on implicitWidth {
                NumberAnimation {
                    duration: Theme.shortDuration
                    easing.type: Theme.standardEasing
                }
            }

            Row {
                id: itemsRow

                anchors.centerIn: parent
                spacing: Theme.spacingXS

                Repeater {
                    model: items

                    delegate: Rectangle {
                        required property var modelData

                        readonly property bool active: modelData.active
                        readonly property string faviconPath: modelData.service
                            ? root.faviconPathFor(modelData.service.port) : ""

                        width: root.iconSize * 1.4
                        height: root.iconSize * 1.4
                        radius: width / 2
                        // No tinted disc behind a real favicon; keep the circle
                        // only for generic icons so it reads as a badge.
                        color: faviconPath !== "" ? "transparent"
                            : (active ? Theme.primaryLight : Theme.surfaceHover)
                        opacity: active ? 1.0 : 0.35

                        Image {
                            visible: faviconPath !== ""
                            anchors.centerIn: parent
                            width: root.iconSize
                            height: root.iconSize
                            source: faviconPath !== "" ? "file://" + faviconPath : ""
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            asynchronous: true
                        }

                        DankIcon {
                            visible: faviconPath === ""
                            anchors.centerIn: parent
                            name: {
                                if (modelData.icon)
                                    return modelData.icon
                                if (modelData.range)
                                    return "filter_alt"
                                return root.iconForItem(modelData)
                            }
                            size: root.iconSize * 0.75
                            color: active ? root.classColor(modelData.service ? modelData.service.classification : "") : Theme.surfaceText
                        }

                        // Dimmed sleep state for offline exact watches.
                        DankIcon {
                            visible: !active
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            name: "bedtime"
                            size: root.iconSize * 0.4
                            color: Theme.surfaceText
                        }
                    }
                }
            }
        }
    }

    verticalBarPill: Component {
        // Transparent content; BasePill owns background, hover, and clicks.
        Item {
            readonly property var items: root.barItems

            implicitWidth: root.widgetThickness
            implicitHeight: items.length === 0 ? 0 : itemsCol.implicitHeight + Theme.spacingM * 2

            Behavior on implicitHeight {
                NumberAnimation {
                    duration: Theme.shortDuration
                    easing.type: Theme.standardEasing
                }
            }

            Column {
                id: itemsCol

                anchors.centerIn: parent
                spacing: Theme.spacingXS

                Repeater {
                    model: items

                    delegate: Rectangle {
                        required property var modelData

                        readonly property bool active: modelData.active
                        readonly property string faviconPath: modelData.service
                            ? root.faviconPathFor(modelData.service.port) : ""

                        width: root.iconSize * 1.4
                        height: root.iconSize * 1.4
                        radius: width / 2
                        // No tinted disc behind a real favicon; keep the circle
                        // only for generic icons so it reads as a badge.
                        color: faviconPath !== "" ? "transparent"
                            : (active ? Theme.primaryLight : Theme.surfaceHover)
                        opacity: active ? 1.0 : 0.35

                        Image {
                            visible: faviconPath !== ""
                            anchors.centerIn: parent
                            width: root.iconSize
                            height: root.iconSize
                            source: faviconPath !== "" ? "file://" + faviconPath : ""
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            asynchronous: true
                        }

                        DankIcon {
                            visible: faviconPath === ""
                            anchors.centerIn: parent
                            name: modelData.icon || (modelData.range ? "filter_alt" : "lan")
                            size: root.iconSize * 0.75
                            color: active ? root.classColor(modelData.service ? modelData.service.classification : "") : Theme.surfaceText
                        }
                    }
                }
            }
        }
    }

    // ---- Popup: all discovered services in 1000-9999, sorted by port,
    // with technical details and watch controls. ----
    // PopoutComponent needs explicit usable dimensions; popoutHeight defaults
    // to 0 in PluginComponent, which collapses the popup window to nothing
    // (the bar widget appears dead when clicked).
    popoutWidth: 400
    popoutHeight: 520

    popoutContent: Component {
        PopoutComponent {
            headerText: "Local Services"
            detailsText: root.lastError !== ""
                ? "Discovery error: " + root.lastError
                : ("Listening TCP ports 1000-9999 · scanned " +
                   (root.lastScanAt > 0 ? Qt.formatTime(new Date(root.lastScanAt), "hh:mm:ss") : "never"))
            showCloseButton: true

            // PluginPopout sizes its window from the content's implicitHeight.
            // An anchored ListView contributes nothing to implicitHeight, which
            // collapsed the popup to a header-only sliver. Give the list an
            // explicit height instead of anchors.fill.
            ListView {
                id: serviceList

                width: parent.width - Theme.spacingM * 2
                x: Theme.spacingM
                height: Math.min(contentHeight, 380)
                spacing: Theme.spacingXS
                clip: true
                model: root.visibleServices()

                delegate: Rectangle {
                    id: delegateRoot

                    required property var modelData

                    width: serviceList.width
                    height: svcCol.implicitHeight + Theme.spacingS * 2
                    radius: Theme.cornerRadius
                    color: Theme.surfaceHover

                    property bool expanded: false

                    Column {
                        id: svcCol

                        anchors.fill: parent
                        anchors.margins: Theme.spacingS
                        spacing: Theme.spacingXXS

                        // Collapsed summary row: icon, label, address, class chip, pin.
                        // Clicking the row toggles the expanded technical details.
                        Item {
                            id: summaryRow

                            width: parent.width
                            height: Math.max(titleText.implicitHeight, pinButton.height)

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: delegateRoot.expanded = !delegateRoot.expanded
                            }

                            RowLayout {
                                anchors.left: parent.left
                                anchors.right: pinButton.left
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Theme.spacingXS

                                Item {
                                    width: Theme.iconSize
                                    height: Theme.iconSize

                                    Image {
                                        readonly property string favPath:
                                            root.faviconPathFor(modelData.port)

                                        anchors.centerIn: parent
                                        width: parent.width
                                        height: parent.height
                                        visible: favPath !== ""
                                        source: favPath !== "" ? "file://" + favPath : ""
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                        asynchronous: true
                                    }

                                    DankIcon {
                                        readonly property string favPath:
                                            root.faviconPathFor(modelData.port)

                                        anchors.centerIn: parent
                                        visible: favPath === ""
                                        name: root.iconForItem({ "icon": modelData.icon || "", "service": modelData })
                                        size: Theme.iconSize
                                        color: root.classColor(modelData.classification)
                                    }
                                }

                                Column {
                                    Layout.fillWidth: true

                                    StyledText {
                                        id: titleText

                                        text: {
                                            const custom = root.settingsLabels[String(modelData.port)]
                                            if (custom)
                                                return custom
                                            const id = root.shortIdentity(modelData)
                                            return id !== "" ? id : ("Port " + modelData.port)
                                        }
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.bold: true
                                        // Accent-tinted but contrast-safe: blend the
                                        // theme accent 35% into the surface text color.
                                        color: Qt.lighter(
                                            Qt.rgba(
                                                Theme.primary.r * 0.35 + Theme.surfaceText.r * 0.65,
                                                Theme.primary.g * 0.35 + Theme.surfaceText.g * 0.65,
                                                Theme.primary.b * 0.35 + Theme.surfaceText.b * 0.65,
                                                1), 1.15)
                                    }

                                    StyledText {
                                        text: "port " + modelData.port
                                        font.pixelSize: Theme.fontSizeSmall
                                        color: Theme.surfaceVariantText
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                        width: parent.width
                                    }
                                }
                            }

                            // Classification indicator: DEV renders as the logo of
                            // the terminal/editor that launched the server (generic
                            // code glyph when undetectable, e.g. inside tmux);
                            // PREVIEW/SERVICE keep the readable text chip.
                            Rectangle {
                                id: classChip

                                visible: modelData.classification !== "UNKNOWN"
                                anchors.right: pinButton.left
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                readonly property bool isDev: modelData.classification === "DEV"
                                readonly property string originPath: isDev ? root.devOriginPathFor(modelData.port) : ""
                                // DEV badges get their own generous size so app
                                // logos keep their detail; text chips stay compact.
                                width: isDev ? height : classChipText.implicitWidth + Theme.spacingS * 2
                                height: isDev ? 42 : pinButton.height * 0.7
                                radius: height / 2
                                color: "transparent"
                                // No ring when a real app logo fills the badge;
                                // keep the border only for the generic fallback.
                                border.color: root.classColor(modelData.classification)
                                border.width: (isDev && originPath !== "") ? 0 : 1

                                Image {
                                    visible: parent.isDev && parent.originPath !== ""
                                    anchors.centerIn: parent
                                    width: parent.height * 0.9
                                    height: parent.height * 0.9
                                    source: parent.originPath !== "" ? "file://" + parent.originPath : ""
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                    asynchronous: true
                                }

                                DankIcon {
                                    visible: parent.isDev && parent.originPath === ""
                                    anchors.centerIn: parent
                                    name: "code"
                                    size: parent.height * 0.65
                                    color: root.classColor("DEV")
                                }

                                StyledText {
                                    id: classChipText

                                    anchors.centerIn: parent
                                    visible: !parent.isDev
                                    text: modelData.classification
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: root.classColor(modelData.classification)
                                }
                            }

                            // Pinning is never gated by classification.
                            // Icon-only toggle using one reliable glyph:
                            // outline pin when unpinned, filled primary-accent
                            // pin when pinned. Custom instead of DankButton
                            // because DankButton exposes neither fill nor a
                            // compact width.
                            Rectangle {
                                id: pinButton

                                readonly property bool pinned: root.isExactWatched(modelData.port)
                                readonly property bool hovered: pinMouse.containsMouse

                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: 30
                                height: 30
                                radius: Theme.cornerRadius
                                color: hovered ? Theme.primaryHover : "transparent"

                                DankIcon {
                                    anchors.centerIn: parent
                                    name: "push_pin"
                                    size: Theme.iconSizeSmall
                                    filled: parent.pinned
                                    color: parent.pinned ? Theme.primary : Theme.surfaceText
                                }

                                MouseArea {
                                    id: pinMouse

                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.toggleExactWatch(modelData.port)
                                }
                            }
                        }

                        // Expanded technical details, one labelled field per line.
                        Column {
                            id: detailsCol

                            visible: delegateRoot.expanded
                            width: parent.width
                            spacing: 2

                            component DetailRow: Row {
                                required property string label
                                required property string value

                                spacing: Theme.spacingXS
                                width: parent.width

                                StyledText {
                                    text: parent.label
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceVariantText
                                    verticalAlignment: Text.AlignTop
                                }

                                StyledText {
                                    width: parent.width - parent.children[0].implicitWidth - Theme.spacingXS
                                    text: parent.value
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceText
                                    wrapMode: Text.WrapAnywhere
                                    horizontalAlignment: Text.AlignLeft
                                    elide: Text.ElideRight
                                    maximumLineCount: 3
                                }
                            }

                            DetailRow { label: "pid";       value: modelData.pid !== "" ? modelData.pid : "n/a" }
                            DetailRow { label: "process";   value: modelData.process !== "" ? modelData.process : "n/a" }
                            DetailRow { label: "directory"; value: modelData.cwd !== "" ? modelData.cwd : "n/a" }
                            DetailRow { label: "command";   value: modelData.command !== "" ? modelData.command : "n/a" }
                            DetailRow { label: "confidence"; value: modelData.confidence }
                            DetailRow { label: "evidence";  value: modelData.evidence }
                            DetailRow {
                                label: "watch"
                                value: root.isExactWatched(modelData.port)
                                    ? "exact pin"
                                    : (root.rangeWatchedFor(modelData.port)
                                        ? "range " + root.rangeWatchedFor(modelData.port).lo + "-" + root.rangeWatchedFor(modelData.port).hi
                                        : "not watched")
                            }
                        }
                    }
                }

                footer: Item {
                    width: serviceList.width
                    height: addCol.implicitHeight + Theme.spacingM

                    Column {
                        id: addCol

                        anchors.top: parent.top
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: Theme.spacingXS

                        StyledText {
                            text: "Add watch (exact port or range, e.g. 3000-3099)"
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceText
                        }

                        Row {
                            spacing: Theme.spacingXS

                            DankTextField {
                                id: watchInput

                                width: 180
                                placeholderText: "3000 or 3000-3099"
                            }

                            DankButton {
                                text: "Watch"
                                onClicked: {
                                    const t = watchInput.text.trim()
                                    const m = t.match(/^(\d+)$/)
                                    const r = t.match(/^(\d+)\s*-\s*(\d+)$/)
                                    if (m) {
                                        root.setExactWatches(root.settingsExactWatches.concat([parseInt(m[1])]).filter(function(v, i, a) { return a.indexOf(v) === i }))
                                        watchInput.text = ""
                                    } else if (r && parseInt(r[1]) <= parseInt(r[2])) {
                                        root.setRangeWatches(root.settingsRangeWatches.concat([{ "lo": parseInt(r[1]), "hi": parseInt(r[2]) }]))
                                        watchInput.text = ""
                                    }
                                }
                            }
                        }

                        Flow {
                            width: serviceList.width
                            spacing: Theme.spacingXS

                            Repeater {
                                model: root.settingsExactWatches.concat(root.settingsRangeWatches.map(function(r) { return r.lo + "-" + r.hi }))

                                delegate: DankButton {
                                    required property var modelData

                                    text: "✕ " + modelData
                                    onClicked: {
                                        const p = parseInt(modelData)
                                        if (isFinite(p) && String(p) === String(modelData))
                                            root.toggleExactWatch(p)
                                        else {
                                            const m = String(modelData).match(/^(\d+)-(\d+)$/)
                                            if (m)
                                                root.toggleRangeWatch(parseInt(m[1]), parseInt(m[2]))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
