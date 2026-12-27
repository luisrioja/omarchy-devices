# Devices (luisrioja.devices)

An Omarchy bar panel to pick the default microphone and camera, and to switch
cameras or capture cards off so apps stop grabbing them.

Open it from the webcam icon on the bar or with **SUPER + CTRL + M**
(`omarchy-shell shell toggle luisrioja.devices`).

## Install

```bash
omarchy plugin add https://github.com/luisrioja/omarchy-devices.git --enable --yes
omarchy bar put luisrioja.devices --after omarchy.audio
~/.config/omarchy/plugins/luisrioja.devices/install.sh   # backend for the camera switches (sudo)
```

For the hotkey, add to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + CTRL + M", "Devices", { panel = "luisrioja.devices" })
```

## Keys

| Key | Does |
| --- | --- |
| `j` / `k`, arrows | move |
| Enter / Space | make the row the default (a switched-off camera is switched on) |
| `h` / `l`, Left / Right | switch the camera off / on |
| Tab | neighbouring panel |
| Esc | close |

## What each part does

- **Microphone**: makes it PipeWire's default input and moves whatever is
  recording onto it (`omarchy-audio-input-set-default`, as the Audio panel does).
- **Camera, picked**: makes it PipeWire's default video source
  (`wpctl set-default`). Apps that open cameras through PipeWire follow it;
  browsers, Zoom and most other apps open `/dev/video*` directly and offer the
  lowest-numbered camera first, whatever the default.
- **Camera, switched off**: de-authorizes its USB video interfaces, so the
  kernel drops its `/dev/video*` nodes and *no* app can see it, browsers
  included. Its other interfaces (a capture card's audio) keep working. It
  stays off after unplugging it or rebooting, until it is switched on again.

## Backend

Switching cameras off needs root. `install.sh` installs:

- `/usr/local/bin/devices-camera-power` (`bin/devices-camera-power`)
- `/etc/sudoers.d/devices-camera-power`: `%wheel` may run that script with no
  password; it only accepts a USB id such as `07ca:1513`
- `/etc/udev/rules.d/90-devices-camera-power.rules`: re-applies the switched-off
  cameras whenever a USB video interface appears

The remembered state is `/var/lib/devices-camera-power/off` (one `vid:pid` per
line). `uninstall.sh` switches every camera back on and removes all of it.

After editing `bin/devices-camera-power`, install it again (`sudo ./install.sh`):
the panel runs the copy in `/usr/local/bin`.

From a terminal:

```bash
devices-camera-power status                 # cameras switched off
sudo devices-camera-power off 07ca:1513     # Live Gamer Portable 2 Plus off
sudo devices-camera-power on 07ca:1513
bin/devices-cameras | jq                    # what the panel lists
```
