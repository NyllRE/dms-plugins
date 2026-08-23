import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.Modules.Plugins

// User-facing configuration only. Runtime discovery snapshots and favicon
// cache metadata live in plugin state (see Component.qml), not here.
PluginSettings {
    id: root

    pluginId: "localServices"

    StringSetting {
        settingKey: "exactWatches"
        label: "Exact port watches"
        description: "Comma-separated ports always shown on the DankBar, dimmed when offline. Example: 3000,5173"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "rangeWatches"
        label: "Range watches"
        description: "Comma-separated ranges shown on the DankBar only while members are active. Example: 3000-3099,8000-8099"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "ignoredPorts"
        label: "Ignored ports"
        description: "Comma-separated ports hidden from discovery and the popup. Example: 9050"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "labels"
        label: "Port labels"
        description: "JSON map of port to display name. Example: {\"3000\": \"Frontend\"}"
        defaultValue: "{}"
    }

    StringSetting {
        settingKey: "iconOverrides"
        label: "Icon overrides"
        description: "JSON map of port to Material icon name. Example: {\"3000\": \"web\"}"
        defaultValue: "{}"
    }

    SliderSetting {
        settingKey: "refreshSeconds"
        label: "Refresh interval (seconds)"
        description: "How often to scan for listening services."
        defaultValue: 5
        minimum: 2
        maximum: 60
    }

    ToggleSetting {
        settingKey: "showFavicons"
        label: "Favicon lookup"
        description: "Best-effort HTTP favicon fetch from discovered local services."
        defaultValue: true
    }
}
