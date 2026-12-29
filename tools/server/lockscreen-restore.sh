#!/bin/bash
SHELLPID=$(pgrep -u mtx -x gnome-shell | head -1)
ADDR=$(tr '\0' '\n' < /proc/$SHELLPID/environ | grep -m1 '^DBUS_SESSION_BUS_ADDRESS=' | cut -d= -f2-)
export DBUS_SESSION_BUS_ADDRESS="$ADDR"

echo "== 恢复原值 =="
gsettings set org.gnome.desktop.screensaver lock-enabled true
gsettings set org.gnome.desktop.session idle-delay 300
gsettings set org.gnome.desktop.screensaver idle-activation-enabled true
echo -n "lock-enabled: "; gsettings get org.gnome.desktop.screensaver lock-enabled
echo -n "idle-delay: "; gsettings get org.gnome.desktop.session idle-delay
echo -n "idle-activation-enabled: "; gsettings get org.gnome.desktop.screensaver idle-activation-enabled

echo
echo "== grdctl 是否支持关闭 handover/重定向 =="
grdctl --help 2>&1 | head -30
