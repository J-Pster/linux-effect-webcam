#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DEVICE=""
WIDTH=1920
HEIGHT=1080
FPS=30
BLUR=12
MODEL="models/rvm_mobilenetv3_fp32.onnx"
THREADS=4
SHORTCUT="<Primary><Alt>c"
VIDEO_NR=10
INSTALL_CAMERACTRLS=1
SETUP_GNOME_SHORTCUT=1
AUTO_YES=0

usage() {
    cat <<EOF
Usage: ./install.sh [options]

Options:
  --device PATH           Webcam V4L2 path (default: auto-detect in /dev/v4l/by-id)
  --resolution WxH        Canvas and camera resolution (default: 1920x1080)
  --fps N                 Framerate (default: 30)
  --blur N                Background blur radius, 0 removes background (default: 12)
  --model NAME            ONNX model inside obs-backgroundremoval (default: models/rvm_mobilenetv3_fp32.onnx)
  --threads N             CPU threads for inference (default: 4)
  --shortcut BINDING      GNOME keybinding (default: <Primary><Alt>c)
  --video-nr N            Loopback /dev/videoN index (default: 10)
  --no-cameractrls        Skip installing Cameractrls Flatpak
  --no-gnome-shortcut     Skip registering the GNOME keyboard shortcut
  -y, --yes               Non-interactive mode (accept defaults)
  -h, --help              Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --device) DEVICE="$2"; shift 2 ;;
        --resolution)
            WIDTH="${2%x*}"
            HEIGHT="${2#*x}"
            shift 2
            ;;
        --fps) FPS="$2"; shift 2 ;;
        --blur) BLUR="$2"; shift 2 ;;
        --model) MODEL="$2"; shift 2 ;;
        --threads) THREADS="$2"; shift 2 ;;
        --shortcut) SHORTCUT="$2"; shift 2 ;;
        --video-nr) VIDEO_NR="$2"; shift 2 ;;
        --no-cameractrls) INSTALL_CAMERACTRLS=0; shift ;;
        --no-gnome-shortcut) SETUP_GNOME_SHORTCUT=0; shift ;;
        -y|--yes) AUTO_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
    esac
done

log() { printf "\n==> %s\n" "$1"; }

detect_webcam() {
    if [[ -n "$DEVICE" ]]; then
        echo "$DEVICE"
        return
    fi

    local candidates=()
    if [[ -d /dev/v4l/by-id ]]; then
        while IFS= read -r path; do
            candidates+=("$path")
        done < <(find /dev/v4l/by-id -maxdepth 1 -type l -name '*-video-index0' | sort)
    fi

    if [[ ${#candidates[@]} -eq 0 && -e /dev/video0 ]]; then
        candidates+=("/dev/video0")
    fi

    if [[ ${#candidates[@]} -eq 0 ]]; then
        echo "No webcam detected in /dev/v4l/by-id or /dev/video0." >&2
        echo "Plug in your camera or pass --device /dev/videoX." >&2
        exit 1
    fi

    if [[ ${#candidates[@]} -eq 1 || "$AUTO_YES" -eq 1 ]]; then
        echo "${candidates[0]}"
        return
    fi

    echo "Multiple webcams found:" >&2
    local i=1
    for cam in "${candidates[@]}"; do
        echo "  $i) $(basename "$cam") -> $cam" >&2
        ((i++))
    done
    read -rp "Pick a camera [1-${#candidates[@]}] (default 1): " choice
    choice="${choice:-1}"
    echo "${candidates[$((choice - 1))]}"
}

install_system_deps() {
    log "Checking system dependencies (flatpak, v4l-utils, v4l2loopback)"

    local missing=()
    command -v flatpak >/dev/null 2>&1 || missing+=(flatpak)
    command -v v4l2-ctl >/dev/null 2>&1 || missing+=(v4l-utils)
    command -v notify-send >/dev/null 2>&1 || missing+=(libnotify-bin)

    local need_loopback_pkg=0
    if ! modinfo v4l2loopback >/dev/null 2>&1; then
        need_loopback_pkg=1
    fi

    if [[ ${#missing[@]} -gt 0 || "$need_loopback_pkg" -eq 1 ]]; then
        if command -v apt-get >/dev/null 2>&1; then
            [[ "$need_loopback_pkg" -eq 1 ]] && missing+=(v4l2loopback-dkms)
            sudo apt-get update -qq
            sudo apt-get install -y "${missing[@]}"
        elif command -v dnf >/dev/null 2>&1; then
            local dnf_pkgs=()
            for p in "${missing[@]}"; do
                [[ "$p" == "libnotify-bin" ]] && dnf_pkgs+=(libnotify) || dnf_pkgs+=("$p")
            done
            [[ "$need_loopback_pkg" -eq 1 ]] && dnf_pkgs+=(v4l2loopback)
            sudo dnf install -y "${dnf_pkgs[@]}"
        elif command -v pacman >/dev/null 2>&1; then
            local pac_pkgs=()
            for p in "${missing[@]}"; do
                [[ "$p" == "libnotify-bin" ]] && pac_pkgs+=(libnotify) || pac_pkgs+=("$p")
            done
            [[ "$need_loopback_pkg" -eq 1 ]] && pac_pkgs+=(v4l2loopback-dkms)
            sudo pacman -S --needed --noconfirm "${pac_pkgs[@]}"
        else
            echo "Unsupported package manager. Install flatpak, v4l-utils, libnotify, and v4l2loopback manually." >&2
            exit 1
        fi
    else
        echo "All system packages and v4l2loopback kernel module are already present."
    fi
}

setup_v4l2loopback() {
    log "Configuring v4l2loopback virtual camera (/dev/video${VIDEO_NR})"
    echo "options v4l2loopback devices=1 video_nr=${VIDEO_NR} card_label=\"OBS Virtual Camera\" exclusive_caps=1" \
        | sudo tee /etc/modprobe.d/v4l2loopback.conf >/dev/null
    echo "v4l2loopback" | sudo tee /etc/modules-load.d/v4l2loopback.conf >/dev/null

    if ! lsmod | grep -q "^v4l2loopback "; then
        sudo modprobe v4l2loopback
    fi
    echo "Virtual camera module active."
}

install_flatpaks() {
    log "Installing OBS Studio and Background Removal plugin from Flathub"
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

    local apps=(
        com.obsproject.Studio
        com.obsproject.Studio.Plugin.BackgroundRemoval
    )
    if [[ "$INSTALL_CAMERACTRLS" -eq 1 ]]; then
        apps+=(hu.irl.cameractrls)
    fi

    flatpak install -y --user flathub "${apps[@]}"
}

write_obs_config() {
    local cam_device="$1"
    log "Writing OBS Studio profile and scene for ${cam_device}"

    local obs_dir="$HOME/.var/app/com.obsproject.Studio/config/obs-studio"
    mkdir -p "$obs_dir/basic/profiles/Webcam" "$obs_dir/basic/scenes"

    # Packed V4L2 values used by OBS linux-v4l2 plugin
    # MJPG FourCC = 'M' | 'J'<<8 | 'P'<<16 | 'G'<<24 = 1196444237
    local pixelformat=1196444237
    local resolution=$(( (WIDTH << 16) | HEIGHT ))
    local framerate=$(( (1 << 16) | FPS ))

    if [[ ! -f "$obs_dir/global.ini" ]]; then
        cat > "$obs_dir/global.ini" <<EOF
[General]
FirstRun=true
EnableAutoUpdates=false

[BasicWindow]
SysTrayEnabled=true
SysTrayWhenStarted=true
MinimizeToTray=true
PreviewEnabled=true
EOF
    fi

    if [[ ! -f "$obs_dir/user.ini" ]]; then
        cat > "$obs_dir/user.ini" <<EOF
[Basic]
Profile=Webcam
ProfileDir=Webcam
SceneCollection=Webcam
SceneCollectionFile=Webcam

[BasicWindow]
SysTrayEnabled=true
SysTrayWhenStarted=true
MinimizeToTray=true
PreviewEnabled=true
EOF
    fi

    cat > "$obs_dir/basic/profiles/Webcam/basic.ini" <<EOF
[General]
Name=Webcam

[Video]
BaseCX=${WIDTH}
BaseCY=${HEIGHT}
OutputCX=${WIDTH}
OutputCY=${HEIGHT}
FPSType=0
FPSCommon=${FPS}
ScaleType=bicubic

[Output]
Mode=Simple

[Audio]
SampleRate=48000
ChannelSetup=Stereo
EOF

    cat > "$obs_dir/basic/scenes/Webcam.json" <<EOF
{
    "current_program_scene": "Webcam",
    "current_scene": "Webcam",
    "current_transition": "Fade",
    "groups": [],
    "name": "Webcam",
    "quick_transitions": [
        {
            "duration": 300,
            "fade_to_black": false,
            "hotkeys": [],
            "id": 1,
            "name": "Cut"
        },
        {
            "duration": 300,
            "fade_to_black": false,
            "hotkeys": [],
            "id": 2,
            "name": "Fade"
        }
    ],
    "scene_order": [
        {
            "name": "Webcam"
        }
    ],
    "sources": [
        {
            "balance": 0.5,
            "deinterlace_field_order": 0,
            "deinterlace_mode": 0,
            "enabled": true,
            "flags": 0,
            "hotkeys": {},
            "id": "v4l2_input",
            "mixers": 0,
            "monitoring_type": 0,
            "muted": false,
            "name": "Webcam",
            "prev_ver": 536870912,
            "private_settings": {},
            "push-to-mute": false,
            "push-to-mute-delay": 0,
            "push-to-talk": false,
            "push-to-talk-delay": 0,
            "settings": {
                "auto_reset": false,
                "device_id": "${cam_device}",
                "framerate": ${framerate},
                "input": 0,
                "pixelformat": ${pixelformat},
                "resolution": ${resolution}
            },
            "sync": 0,
            "uuid": "a1b2c3d4-1111-4222-8333-000000000001",
            "versioned_id": "v4l2_input",
            "volume": 1.0,
            "filters": [
                {
                    "balance": 0.5,
                    "deinterlace_field_order": 0,
                    "deinterlace_mode": 0,
                    "enabled": true,
                    "flags": 0,
                    "hotkeys": {},
                    "id": "background_removal",
                    "mixers": 0,
                    "monitoring_type": 0,
                    "muted": false,
                    "name": "Background Blur (AI)",
                    "prev_ver": 536870912,
                    "private_settings": {},
                    "push-to-mute": false,
                    "push-to-mute-delay": 0,
                    "push-to-talk": false,
                    "push-to-talk-delay": 0,
                    "settings": {
                        "blur_background": ${BLUR},
                        "feather": 0.2,
                        "model_select": "${MODEL}",
                        "numThreads": ${THREADS},
                        "smooth_contour": 0.5,
                        "useGPU": "cpu"
                    },
                    "sync": 0,
                    "uuid": "a1b2c3d4-1111-4222-8333-000000000002",
                    "versioned_id": "background_removal",
                    "volume": 1.0
                }
            ]
        },
        {
            "balance": 0.5,
            "deinterlace_field_order": 0,
            "deinterlace_mode": 0,
            "enabled": true,
            "flags": 0,
            "hotkeys": {},
            "id": "scene",
            "mixers": 0,
            "monitoring_type": 0,
            "muted": false,
            "name": "Webcam",
            "prev_ver": 536870912,
            "private_settings": {},
            "push-to-mute": false,
            "push-to-mute-delay": 0,
            "push-to-talk": false,
            "push-to-talk-delay": 0,
            "settings": {
                "custom_size": false,
                "id_counter": 2,
                "items": [
                    {
                        "align": 5,
                        "blend_method": "default",
                        "blend_type": "normal",
                        "bounds": {
                            "x": ${WIDTH}.0,
                            "y": ${HEIGHT}.0
                        },
                        "bounds_align": 0,
                        "bounds_crop": false,
                        "bounds_type": 2,
                        "crop_bottom": 0,
                        "crop_left": 0,
                        "crop_right": 0,
                        "crop_top": 0,
                        "group_item_backup": false,
                        "hide_transition": {
                            "duration": 0
                        },
                        "id": 1,
                        "locked": false,
                        "name": "Webcam",
                        "pos": {
                            "x": 0.0,
                            "y": 0.0
                        },
                        "private_settings": {},
                        "rot": 0.0,
                        "scale": {
                            "x": 1.0,
                            "y": 1.0
                        },
                        "scale_filter": "disable",
                        "show_transition": {
                            "duration": 0
                        },
                        "source_uuid": "a1b2c3d4-1111-4222-8333-000000000001",
                        "visible": true
                    }
                ]
            },
            "sync": 0,
            "uuid": "a1b2c3d4-1111-4222-8333-000000000003",
            "versioned_id": "scene",
            "volume": 1.0
        }
    ],
    "transition_duration": 300,
    "transitions": []
}
EOF
}

install_toggle_and_launcher() {
    log "Installing On/Off Cam script and application launcher"
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications"

    install -m 755 "$SCRIPT_DIR/scripts/on-off-cam" "$HOME/.local/bin/on-off-cam"

    cat > "$HOME/.local/share/applications/on-off-cam.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=On/Off Cam
Comment=Toggle OBS Virtual Camera with AI background blur
Exec=${HOME}/.local/bin/on-off-cam
Icon=camera-video
Terminal=false
Categories=AudioVideo;Video;
EOF
}

setup_gnome_shortcut() {
    if [[ "$SETUP_GNOME_SHORTCUT" -ne 1 ]]; then
        return
    fi
    if ! command -v gsettings >/dev/null 2>&1 || [[ "${XDG_CURRENT_DESKTOP:-}" != *GNOME* ]]; then
        echo "GNOME not detected. Bind ${HOME}/.local/bin/on-off-cam in your desktop environment settings."
        return
    fi

    log "Registering GNOME keyboard shortcut (${SHORTCUT} -> On/Off Cam)"

    local slot_path="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/on-off-cam/"
    local schema="org.gnome.settings-daemon.plugins.media-keys"
    local current
    current="$(gsettings get "$schema" custom-keybindings)"

    if [[ "$current" != *"$slot_path"* ]]; then
        local updated
        updated="$(python3 -c "
import ast, sys
raw = sys.argv[1]
slot = sys.argv[2]
items = [] if raw.startswith('@as') else ast.literal_eval(raw)
if slot not in items:
    items.append(slot)
print(repr(items))
" "$current" "$slot_path")"
        gsettings set "$schema" custom-keybindings "$updated"
    fi

    gsettings set "${schema}.custom-keybinding:${slot_path}" name "On/Off Cam"
    gsettings set "${schema}.custom-keybinding:${slot_path}" command "${HOME}/.local/bin/on-off-cam"
    gsettings set "${schema}.custom-keybinding:${slot_path}" binding "$SHORTCUT"
}

main() {
    local cam_device
    cam_device="$(detect_webcam)"
    echo "Using webcam: $cam_device (${WIDTH}x${HEIGHT} @ ${FPS}fps, blur=${BLUR})"

    install_system_deps
    setup_v4l2loopback
    install_flatpaks
    write_obs_config "$cam_device"
    install_toggle_and_launcher
    setup_gnome_shortcut

    log "Done"
    echo "Press Ctrl+Alt+C (or run 'on-off-cam' / open 'On/Off Cam' from your app menu) to toggle the virtual camera."
    echo "Then pick 'OBS Virtual Camera' in Google Meet, Zoom, Discord, or Teams."
}

main "$@"
