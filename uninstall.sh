#!/usr/bin/env bash
# Removes the Devices panel backend, switching every camera it turned off back
# on first. Does not touch the plugin itself: use
# `omarchy plugin disable luisrioja.devices` for that.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- bash "$(readlink -f -- "$0")" "$@"
fi

if [ -x /usr/local/bin/devices-camera-power ]; then
  for id in $(/usr/local/bin/devices-camera-power status); do
    /usr/local/bin/devices-camera-power on "$id" || true
  done
fi

rm -f /etc/udev/rules.d/90-devices-camera-power.rules
udevadm control --reload 2>/dev/null || true
rm -f /etc/sudoers.d/devices-camera-power
rm -f /usr/local/bin/devices-camera-power
rm -rf /var/lib/devices-camera-power

echo "Backend removed."
