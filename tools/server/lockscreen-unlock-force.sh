#!/bin/bash
SHELLPID=$(pgrep -u mtx -x gnome-shell | head -1)
ADDR=$(tr '\0' '\n' < /proc/$SHELLPID/environ | grep -m1 '^DBUS_SESSION_BUS_ADDRESS=' | cut -d= -f2-)
export DBUS_SESSION_BUS_ADDRESS="$ADDR"

echo "== 原值（记录备恢复）=="
echo -n "lock-enabled: "; gsettings get org.gnome.desktop.screensaver lock-enabled
echo -n "idle-delay: "; gsettings get org.gnome.desktop.session idle-delay
echo -n "idle-activation-enabled: "; gsettings get org.gnome.desktop.screensaver idle-activation-enabled

echo "== 临时关闭自动锁屏 =="
gsettings set org.gnome.desktop.screensaver lock-enabled false
gsettings set org.gnome.desktop.session idle-delay 0
gsettings set org.gnome.desktop.screensaver idle-activation-enabled false
sleep 1

echo "== 关闭当前锁屏 =="
gdbus call --session --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver --method org.gnome.ScreenSaver.SetActive false
sleep 3

echo "== 验证 =="
gdbus call --session --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver --method org.gnome.ScreenSaver.GetActive
loginctl show-session 3 -p LockedHint
