#!/bin/bash
# Lingmo desktop for Arch-based systems — one-shot installer.
#
#   curl -fsSL https://a80815213.github.io/lingmo-arch/install.sh | sudo bash
#
# What it does, in order:
#   1. adds the [lingmo-arch] repository to /etc/pacman.conf
#   2. imports the repository signing key and marks it locally trusted
#   3. refreshes the pacman databases
#   4. installs lingmo-desktop
#   5. enables seatd, which the display manager needs to reach the GPU
#   6. re-runs systemd-sysusers so any service account the packages declare
#      exists with the right group membership
#
# It is safe to run again: every step checks before it acts.  It never touches
# your current display manager or your existing desktop sessions.

set -euo pipefail

REPO_NAME='lingmo-arch'
REPO_URL='https://a80815213.github.io/lingmo-arch'
KEY_URL="$REPO_URL/lingmo-key.asc"
KEY_ID='AB61722761CB158D6EA2B979C44206C1C1D0386D'
PACMAN_CONF='/etc/pacman.conf'

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m  ! \033[0m%s\n' "$*" >&2; }
die()  { printf '\033[1;31m==> %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- preconditions

[ "$(id -u)" -eq 0 ] || die "请用 root 运行：curl -fsSL $REPO_URL/install.sh | sudo bash"
command -v pacman >/dev/null || die "没找到 pacman，这个脚本只适用于 Arch 系发行版"

if ! command -v systemctl >/dev/null; then
    warn "没检测到 systemd：seatd 和 sysusers 步骤需要你手动处理"
fi

say "目标：$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" || echo '未知发行版')"

# ------------------------------------------------------------------- reachable?

say "检查仓库可达性"
if ! curl -fsS --max-time 20 -o /dev/null "$REPO_URL/$REPO_NAME.db"; then
    die "连不上 $REPO_URL —— 检查网络，或者换一个能访问 GitHub Pages 的网络"
fi

# ------------------------------------------------------------------ 1. the repo

# Prints the file with any previous [lingmo-arch] block removed, so the
# section can be rewritten in place instead of piling up duplicates.
strip_repo_block() {
    awk -v name="[$REPO_NAME]" '
        $0 == name { skip = 1; next }
        skip && /^\[/ { skip = 0 }
        !skip
    ' "$1"
}

write_repo_section() {
    local siglevel="$1" tmp
    tmp=$(mktemp)
    strip_repo_block "$PACMAN_CONF" > "$tmp"
    printf '%s\n' \
        '' \
        "[$REPO_NAME]" \
        "SigLevel = $siglevel" \
        "Server = $REPO_URL" >> "$tmp"
    install -m 0644 "$tmp" "$PACMAN_CONF"
    rm -f "$tmp"
}

if grep -qxF "[$REPO_NAME]" "$PACMAN_CONF"; then
    say "仓库已存在，就地更新配置"
else
    say "添加仓库到 $PACMAN_CONF"
fi
write_repo_section 'Required DatabaseOptional'

# -------------------------------------------------------------- 2. signing key

say "导入签名公钥"
key_ok=0
tmp_key=$(mktemp)
if curl -fsS --max-time 20 -o "$tmp_key" "$KEY_URL"; then
    pacman-key --add "$tmp_key" >/dev/null 2>&1 || true
    if pacman-key --lsign-key "$KEY_ID" >/dev/null 2>&1; then
        key_ok=1
        say "公钥 ${KEY_ID:0:16} 已导入并本地签名"
    fi
else
    warn "公钥下载失败"
fi
rm -f "$tmp_key"

if [ "$key_ok" -eq 0 ]; then
    warn "无法信任公钥，退回到 SigLevel = Never（不校验包签名）"
    write_repo_section 'Never'
fi

# --------------------------------------------------------------- 3. sync

say "刷新 pacman 数据库"
pacman -Syy --noconfirm >/dev/null || die "pacman -Syy 失败"

if ! pacman -Slq "$REPO_NAME" 2>/dev/null | grep -qx 'lingmo-desktop'; then
    die "仓库里没有 lingmo-desktop —— 数据库没同步成功"
fi

# --------------------------------------------------------------- 4. install

say "安装 lingmo-desktop（首次会下载约 400 MB）"
pacman -S --needed --noconfirm lingmo-desktop

# Fonts the desktop is drawn for. Optional: a missing font degrades text
# rendering, it does not stop the session.
if ! pacman -Qq noto-fonts >/dev/null 2>&1; then
    say "安装 Noto 字体（中文与符号覆盖）"
    pacman -S --needed --noconfirm noto-fonts noto-fonts-cjk noto-fonts-emoji \
        >/dev/null 2>&1 || warn "字体安装失败，可跳过"
fi

# ------------------------------------------------------- 5. seatd + accounts

if command -v systemctl >/dev/null; then
    say "启用 seatd（登录界面通过它访问显卡）"
    systemctl enable --now seatd >/dev/null 2>&1 || warn "seatd 启动失败，lingmo-dm 可能无法工作"

    say "刷新系统账号"
    systemd-sysusers >/dev/null 2>&1 || warn "systemd-sysusers 执行失败"

    # seatd's socket is 0770 root:seat. A normal logind login is granted
    # access through logind, but headless VMs, SSH sessions and manual
    # launches have no logind seat — libseat then falls back to seatd and
    # needs membership of the "seat" group. Add the invoking user (SUDO_USER
    # when run via sudo) so the compositor can open /dev/dri in those cases
    # too. The group is created by seatd, a hard dependency of lingmo-aurora.
    target_user="${SUDO_USER:-$(id -un)}"
    if [ "$target_user" != "root" ] && id "$target_user" >/dev/null 2>&1; then
        if getent group seat >/dev/null 2>&1; then
            if id -nG "$target_user" | tr ' ' '\n' | grep -qx seat; then
                say "$target_user 已在 seat 组"
            elif usermod -aG seat "$target_user" >/dev/null 2>&1; then
                say "已将 $target_user 加入 seat 组（让合成器在无 logind 会话时也能访问显卡）"
            else
                warn "无法把 $target_user 加入 seat 组，无图形会话的合成器可能无法启动"
            fi
        else
            warn "seat 组不存在（seatd 未正确安装），跳过加组"
        fi
    fi
fi

# ----------------------------------------------------------------- 6. report

installed=$(pacman -Qq | grep -c '^lingmo-' || true)
say "完成，已安装 $installed 个 Lingmo 包"
echo
cat <<'NEXT'
下一步：

  1. 注销当前会话（或重启）——新加入的 seat 组要重新登录才生效。
     在登录界面的会话选择器里选 "Lingmo"
  2. 登录后打开终端验证：

         pgrep -af lingmo-aurora
         pgrep -af lingmo-filemanager

     两条都有输出就说明桌面起来了。

  · 你的现有桌面没有被改动，Lingmo 只是多了一个登录选项。
  · 想改用 Lingmo 自带的登录界面：

         sudo systemctl disable --now sddm      # 或 gdm / lightdm / plasmalogin
         sudo systemctl enable  --now lingmo-dm

  · 卸载：sudo pacman -Rns lingmo-desktop

NEXT
