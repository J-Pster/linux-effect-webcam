#!/usr/bin/env bash
set -euo pipefail

log() { printf "\n==> %s\n" "$1"; }

log "Stopping OBS Virtual Camera if running"
if command -v flatpak >/dev/null 2>&1; then
    flatpak kill com.obsproject.Studio 2>/dev/null || true
fi

log "Removing On/Off Cam script and app launcher"
rm -f "$HOME/.local/bin/on-off-cam"
rm -f "$HOME/.local/share/applications/on-off-cam.desktop"

if command -v gsettings >/dev/null 2>&1 && [[ "${XDG_CURRENT_DESKTOP:-}" == *GNOME* ]]; then
    log "Removing GNOME keyboard shortcut"
    slot_path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/on-off-cam/"
    schema="org.gnome.settings-daemon.plugins.media-keys"
    current="$(gsettings get "$schema" custom-keybindings 2>/dev/null || echo "@as []")"
    if [[ "$current" == *"$slot_path"* ]]; then
        updated="$(python3 -c "
import ast, sys
raw, slot = sys.argv[1], sys.argv[2]
items = [] if raw.startswith('@as') else ast.literal_eval(raw)
items = [x for x in items if x != slot]
print('@as []' if not items else repr(items))
" "$current" "$slot_path")"
        gsettings set "$schema" custom-keybindings "$updated"
    fi
fi

log "Removing generated OBS Webcam profile and scene"
obs_dir="$HOME/.var/app/com.obsproject.Studio/config/obs-studio"
rm -rf "$obs_dir/basic/profiles/Webcam"
rm -f "$obs_dir/basic/scenes/Webcam.json" "$obs_dir/basic/scenes/Webcam.json.bak"

echo ""
echo "Removed scripts, shortcut, and Webcam scene."
echo "OBS Studio, Cameractrls, and /etc/modprobe.d/v4l2loopback.conf were left untouched."
echo "To remove the Flatpaks too, run:"
echo "  flatpak uninstall --user com.obsproject.Studio com.obsproject.Studio.Plugin.BackgroundRemoval hu.irl.cameractrls"
