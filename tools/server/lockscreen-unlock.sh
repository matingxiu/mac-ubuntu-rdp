#!/bin/bash
SHELLPID=$(pgrep -u mtx -x gnome-shell | head -1)
echo "gnome-shell pid=$SHELLPID"
if [ -z "$SHELLPID" ]; then echo "no gnome-shell"; exit 1; fi
ADDR=$(tr '\0' '\n' < /proc/$SHELLPID/environ | grep -m1 '^DBUS_SESSION_BUS_ADDRESS=' | cut -d= -f2-)
echo "bus=$ADDR"
if [ -z "$ADDR" ]; then echo "no bus addr"; exit 1; fi
export DBUS_SESSION_BUS_ADDRESS="$ADDR"
echo "--- 关闭锁屏 ---"
gdbus call --session --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver --method org.gnome.ScreenSaver.SetActive false 2>&1
sleep 2
echo "--- 验证 ---"
gdbus call --session --dest org.gnome.ScreenSaver --object-path /org/gnome/ScreenSaver --method org.gnome.ScreenSaver.GetActive 2>&1
loginctl show-session 3 -p LockedHint
