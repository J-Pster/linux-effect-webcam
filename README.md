<p align="center">
  <img src="./assets/hero-banner.png" alt="Hero preview of linux-effect-webcam comparing raw webcam input against OBS Virtual Camera with AI background blur, with the Ctrl+Alt+C On/Off Cam shortcut and zero standby CPU stats" width="100%" />
</p>

<p align="center">
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT license badge" />
  <img src="https://img.shields.io/badge/Linux-Ubuntu%20%7C%20Fedora%20%7C%20Arch-1f2937?style=flat-square" alt="Supported Linux distributions" />
  <img src="https://img.shields.io/badge/Video-OBS%20%2B%20v4l2loopback-4f46e5?style=flat-square" alt="OBS Studio and v4l2loopback stack" />
  <img src="https://img.shields.io/badge/Standby-0%25%20CPU%20%7C%200%20MB%20RAM-16a34a?style=flat-square" alt="Zero standby CPU and RAM usage" />
</p>

# linux-effect-webcam

One script that sets up a virtual webcam with AI background blur on Linux and gives you a `Ctrl+Alt+C` shortcut (plus an `On/Off Cam` app menu button) to turn it on before a call and kill it right after.

I built this on Ubuntu 26.04 with a Logitech C922 because Linux has no NVIDIA Broadcast and no Logi Tune. My first attempt was leaving OBS Studio minimized in the tray with the virtual camera running all day, and that backfired fast. When I measured it on my 16-thread desktop, idle OBS with the `rvm_mobilenetv3_fp32.onnx` blur filter at 1080p and 30 fps was eating 565 MB of RAM and between 245% and 550% of a CPU core (roughly 15% to 34% total CPU) even with no call open, plus the webcam LED never turned off.

Turning it into a single toggle solved the whole thing. Press `Ctrl+Alt+C`, wait two seconds for the notification, pick `OBS Virtual Camera` in Google Meet, Zoom, Discord, or Teams, and press `Ctrl+Alt+C` again when the call ends so CPU and RAM drop back to zero.

## Pipeline and standby cost

![Video pipeline from physical webcam through OBS Studio and v4l2loopback to any Linux app, alongside measured standby CPU and RAM comparison between always-on OBS and the On/Off Cam toggle](./assets/architecture-and-benchmark.png)

## What the installer sets up

Running `./install.sh` leaves your existing OBS profiles alone (if you already use OBS, it creates a separate `Webcam` profile and scene) and sets up the whole stack:

- Detects your physical webcam under `/dev/v4l/by-id/` so the device path survives reboots and USB hub swaps.
- Configures `v4l2loopback` (the Linux kernel module that creates a virtual camera at `/dev/video10` named `OBS Virtual Camera`) and loads it on boot via `/etc/modules-load.d/v4l2loopback.conf`.
- Installs `com.obsproject.Studio`, `com.obsproject.Studio.Plugin.BackgroundRemoval`, and `hu.irl.cameractrls` (a GTK GUI for exposure, focus, white balance, zoom, and anti-flicker) from Flathub as user Flatpaks.
- Writes an OBS `Webcam` scene wired to your camera in MJPG 1080p at 30 fps with the `Background Blur (AI)` filter active (blur radius 12, RVM MobileNetV3 model).
- Installs `~/.local/bin/on-off-cam`, adds the `On/Off Cam` launcher to your application menu (you can pin it to your dock), and binds `Ctrl+Alt+C` on GNOME without overwriting your other custom shortcuts.

![Ubuntu GNOME desktop showing the install.sh terminal output, Cameractrls exposure and focus sliders, and the On/Off Cam launcher with Ctrl+Alt+C](./assets/desktop-workflow.png)

## Install

Clone the repo and run the installer:

```bash
git clone https://github.com/J-Pster/linux-effect-webcam.git
cd linux-effect-webcam
chmod +x install.sh uninstall.sh scripts/on-off-cam
./install.sh
```

The script asks for `sudo` once to install missing system packages (`flatpak`, `v4l-utils`, `libnotify`, and `v4l2loopback-dkms` if your kernel does not already ship `v4l2loopback`) and to write the two `/etc/` module files. The Flatpaks, OBS scenes, toggle script, launcher, and GNOME shortcut all live inside your home directory.

## Customizing resolution, blur, or model

You can override the defaults with flags when running `./install.sh`:

| Flag | Default | Purpose |
|---|---|---|
| `--device PATH` | auto-detected | Pick a specific `/dev/videoX` or `/dev/v4l/by-id/...` camera |
| `--resolution WxH` | `1920x1080` | Set canvas and capture size (try `1280x720` to lower CPU during calls) |
| `--fps N` | `30` | Set capture and output framerate |
| `--blur N` | `12` | Blur radius (`0` removes the background completely instead of blurring) |
| `--model NAME` | `models/rvm_mobilenetv3_fp32.onnx` | ONNX model bundled with `obs-backgroundremoval` (for lighter CPU, try `models/mediapipe.onnx`) |
| `--threads N` | `4` | CPU threads given to ONNX Runtime |
| `--shortcut BINDING` | `<Primary><Alt>c` | GNOME keybinding string |
| `--no-cameractrls` | off | Skip installing Cameractrls |
| `--no-gnome-shortcut` | off | Skip GNOME shortcut registration |
| `-y`, `--yes` | off | Accept the first detected webcam without prompting |

If you want to tweak blur strength, add a virtual background image, or apply color grading later, open OBS Studio normally, right-click the `Webcam` source, and edit its filters.

## Daily use

Press `Ctrl+Alt+C` (or click `On/Off Cam` in your app menu) before joining a call. A desktop notification confirms when the virtual camera is up, and pressing the same shortcut after the call kills OBS and releases your physical webcam.

You can also drive the toggle from a terminal or your own window manager binding:

```bash
on-off-cam          # toggle on/off
on-off-cam on       # start virtual camera minimized in tray
on-off-cam off      # stop OBS and release webcam
on-off-cam status   # prints on or off (exit code 0 or 1)
```

## Limits and caveats

I tested this on Ubuntu 26.04.1 LTS (GNOME 50 on Wayland, PipeWire 1.6.2) with Secure Boot enabled. Ubuntu 26.04 ships a Canonical-signed `v4l2loopback` module out of the box, so Secure Boot stayed on with zero extra work. On distros that build `v4l2loopback` through DKMS without a pre-signed module, you will need to enroll a MOK key or disable Secure Boot before `modprobe v4l2loopback` succeeds.

The Flathub build of `obs-backgroundremoval` bundles CPU-only ONNX Runtime (no CUDA provider), so inference runs on your CPU while the virtual camera is on. Automatic shortcut registration also runs on GNOME only, so on KDE Plasma, Hyprland, Sway, or XFCE you bind `~/.local/bin/on-off-cam` in your own keyboard settings.

## Uninstall

Run the uninstaller to remove the script, app launcher, GNOME shortcut, and the generated `Webcam` OBS scene:

```bash
./uninstall.sh
```

It leaves OBS Studio, Cameractrls, and `/etc/modprobe.d/v4l2loopback.conf` alone in case you use them elsewhere, and prints the `flatpak uninstall` command at the end if you want to remove the Flatpaks too.
