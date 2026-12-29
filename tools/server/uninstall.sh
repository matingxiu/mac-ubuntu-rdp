#!/bin/bash
# 卸载「winpr 剪贴板 \uXXXX 还原」垫片，恢复到系统原始行为。
# 用法（在服务端执行）：sudo ./uninstall.sh

set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "请用 sudo 运行：sudo $0" >&2
    exit 1
fi

remove_dropin() {
    local dir="$1"
    local f="$dir/10-clipboard-unescape.conf"
    if [ -f "$f" ]; then
        rm -f "$f"
        rmdir "$dir" 2>/dev/null || true
        echo "  已删除 $f"
    fi
}

echo "== 1/3 删除 drop-in =="
remove_dropin /etc/systemd/system/gnome-remote-desktop.service.d
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    UHOME="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
    for unit in gnome-remote-desktop.service gnome-remote-desktop-handover.service; do
        remove_dropin "$UHOME/.config/systemd/user/$unit.d"
    done
    sudo -u "$SUDO_USER" systemctl --user daemon-reload || true
fi

echo "== 2/3 删除库与源码 =="
rm -f /usr/local/lib/winpr-text-unescape.so /usr/local/src/winpr-text-unescape.c
echo "  已删除 .so 与 .c"

echo "== 3/3 重启服务 =="
systemctl daemon-reload
systemctl restart gnome-remote-desktop.service 2>/dev/null || true
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    sudo -u "$SUDO_USER" systemctl --user restart gnome-remote-desktop.service 2>/dev/null || true
    sudo -u "$SUDO_USER" systemctl --user restart gnome-remote-desktop-handover.service 2>/dev/null || true
fi

echo
echo "卸载完成。可复查：systemctl show gnome-remote-desktop -p Environment（不应再有 LD_PRELOAD）"
