#!/usr/bin/env bash
# Installs the privileged backend of the Devices panel, which switches cameras
# and capture cards off and on:
#   - /usr/local/bin/devices-camera-power                  (the helper script)
#   - /etc/sudoers.d/devices-camera-power                  (%wheel, NOPASSWD, this script only)
#   - /etc/udev/rules.d/90-devices-camera-power.rules      (keep them off after replug / boot)
#
# Picking the default microphone and camera works without it.
set -euo pipefail

SELF=$(readlink -f -- "$0")
cd -- "${SELF%/*}"

if [ "$(id -u)" -ne 0 ]; then
  echo "Re-running with sudo..." >&2
  exec sudo -- bash "$SELF" "$@"
fi

install -m 0755 -o root -g root bin/devices-camera-power /usr/local/bin/devices-camera-power

# Validate the sudoers snippet before dropping it in place.
visudo -cf etc/sudoers.d/devices-camera-power
install -m 0440 -o root -g root etc/sudoers.d/devices-camera-power /etc/sudoers.d/devices-camera-power

install -m 0644 -o root -g root etc/udev/rules.d/90-devices-camera-power.rules \
  /etc/udev/rules.d/90-devices-camera-power.rules
udevadm control --reload

echo
echo "Backend installed. Quick check:"
echo "  devices-camera-power status                  # cameras switched off"
echo "  sudo -n devices-camera-power off 07ca:1513   # must work with no password"
