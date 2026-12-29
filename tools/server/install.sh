#!/bin/bash
# 在 Ubuntu 服务端安装「winpr 剪贴板 \uXXXX 还原」垫片。
#
# 背景：FreeRDP 3.33 起 winpr 把 text/plain 当作 ASCII 并转义成 \uXXXX，
# gnome-remote-desktop 取到的中文就变成 \u9e21 形式。垫片包装 ClipboardGetData() 还原成 UTF-8。
#
# 用法（在服务端执行）：
#   sudo ./install.sh
# 卸载：
#   sudo ./uninstall.sh
#
# 安装内容：
#   /usr/local/src/winpr-text-unescape.c
#   /usr/local/lib/winpr-text-unescape.so
#   /etc/systemd/system/gnome-remote-desktop.service.d/10-clipboard-unescape.conf
#   ~<登录用户>/.config/systemd/user/gnome-remote-desktop.service.d/10-clipboard-unescape.conf
#   ~<登录用户>/.config/systemd/user/gnome-remote-desktop-handover.service.d/10-clipboard-unescape.conf

set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGET_SRC="/usr/local/src/winpr-text-unescape.c"
TARGET_LIB="/usr/local/lib/winpr-text-unescape.so"

if [ "$(id -u)" -ne 0 ]; then
    echo "请用 sudo 运行：sudo $0" >&2
    exit 1
fi

echo "== 1/3 安装源码并编译 =="
install -D -m 0644 "$SRC_DIR/winpr-text-unescape.c" "$TARGET_SRC"
install -d -m 0755 /usr/local/lib
cc -shared -fPIC -O2 -Wall -o "$TARGET_LIB" "$TARGET_SRC" -ldl
chmod 0755 "$TARGET_LIB"
echo "已编译：$TARGET_LIB"

echo "== 2/3 写入 systemd drop-in =="
write_dropin() {
    local dir="$1"
    install -d -m 0755 "$dir"
    printf '# 由 ubuntu-rdp tools/server/install.sh 生成，删除本文件即可还原\n[Service]\nEnvironment=LD_PRELOAD=%s\n' \
        "$TARGET_LIB" > "$dir/10-clipboard-unescape.conf"
    echo "  $dir/10-clipboard-unescape.conf"
}

write_dropin /etc/systemd/system/gnome-remote-desktop.service.d

# 用户级服务（图形会话内实际提供 RDP 的那几个 unit）必须写到真实登录用户的家目录
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    UHOME="$(getent passwd "$SUDO_USER" | cut -d: -f6)"
    for unit in gnome-remote-desktop.service gnome-remote-desktop-handover.service; do
        dir="$UHOME/.config/systemd/user/$unit.d"
        write_dropin "$dir"
        chown -R "$SUDO_USER":"$SUDO_USER" "$dir"
    done
    sudo -u "$SUDO_USER" systemctl --user daemon-reload || true
else
    echo "提示：未通过 sudo 指定登录用户，跳过了用户级 drop-in（请用 sudo 或手动补）" >&2
fi

echo "== 3/3 生效 =="
systemctl daemon-reload
systemctl restart gnome-remote-desktop.service 2>/dev/null || true
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    sudo -u "$SUDO_USER" systemctl --user restart gnome-remote-desktop.service 2>/dev/null || true
    sudo -u "$SUDO_USER" systemctl --user restart gnome-remote-desktop-handover.service 2>/dev/null || true
fi

echo
echo "安装完成。验证："
echo "  systemctl show gnome-remote-desktop -p Environment   # 应包含 LD_PRELOAD=$TARGET_LIB"
echo "  ls -l $TARGET_LIB"
