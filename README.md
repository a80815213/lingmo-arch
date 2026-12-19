# lingmo-arch

Lingmo 桌面环境移植到 **Arch Linux** 的打包仓库。

LingmoOS 官方面向 Debian，这套包把它的桌面环境（compositor、SDK、会话服务、
应用）编成 Arch 的 pacman 包，发布成可以直接 `pacman -S` 的仓库。

目标很简单：让一个已经在跑 Arch Linux（或任意衍生版）
的人，加一个仓库、`pacman -S lingmo-desktop`，重启后就能在登录界面选到 Lingmo。
不需要重装系统，不需要 ISO。

## 安装方式

三种，按省事程度排：

| 方式 | 命令 | 适合 |
|---|---|---|
| **AUR 引导包** | `yay -S lingmo-arch-repo`<br>然后 `sudo pacman -Syy && sudo pacman -S lingmo-desktop` | 习惯 Arch 流程的人；包可被 `yay` 搜索、可 `pacman -Q` 管理 |
| **一键脚本** | `curl -fsSL https://a80815213.github.io/lingmo-arch/install.sh \| sudo bash` | 一条命令搞定，不需要 AUR |
| **手动配置** | 见下节 | 需要完全可控，或写进自动化部署 |

三条路装的是同一批预编译包——**都不会在本地编译 Skia**，下载约 400 MB。

AUR 引导包只做一件事：把签名公钥导入 pacman 的 keyring、把 `[lingmo-arch]`
段写进 `/etc/pacman.conf`。桌面本体仍然来自本仓库的二进制包。详见
[`aur/README.md`](aur/README.md)。

## 从零开始安装

### 前提

- **操作系统**：Arch Linux 或任意衍生版（Manjaro、EndeavourOS、Garuda 等均可）
- **架构**：x86_64
- **磁盘空间**：安装后约 2–3 GB；安装过程需要约 5 GB 临时空间
- **网络**：能访问 GitHub Pages（`a80815213.github.io`）

### 第一步：添加仓库

编辑 `/etc/pacman.conf`，在文件末尾追加：

```
[lingmo-arch]
SigLevel = Required DatabaseOptional
Server = https://a80815213.github.io/lingmo-arch
```

> **关于 `SigLevel`**：仓库里每个 `.pkg.tar.zst` 都有 CI 构建时生成的 `.sig`，
> 但数据库 `lingmo-arch.db` 本身**没有**签名。所以这里写
> `Required DatabaseOptional`——包必须验签，数据库不验。
>
> 如果写成纯 `Required`，`pacman -Syy` 会因为数据库缺签名直接失败。
> 选了 `Required DatabaseOptional` 就必须按第三步导入公钥，否则 pacman 会报
> `signature is unknown trust`。只想快速试用、不想折腾密钥的，可以改成 `Never`。

### 第二步：刷新 pacman 数据库

```bash
sudo pacman -Syy
```

### 第三步：（可选）导入 GPG 公钥

```bash
curl -O https://a80815213.github.io/lingmo-arch/lingmo-key.asc
sudo pacman-key --add lingmo-key.asc
sudo pacman-key --lsign-key AB61722761CB158D6EA2B979C44206C1C1D0386D
```

**不要用 `pacman-key --recv-keys`**——这把钥匙没有发布到任何 keyserver。

### 第四步：安装 Lingmo 桌面

```bash
sudo pacman -S lingmo-desktop
```

`lingmo-desktop` 是元包，装它等于装整套。

### 第五步：重启并选择 Lingmo

```bash
sudo reboot
```

重启后在登录界面的会话选择器里选 **Lingmo**。

> **不会动你现在的桌面。** `lingmo-dm` 装了但不 enable，现有的 sddm/gdm
> 照常工作，Lingmo 只是多出一个登录选项。想换成 Lingmo 自己的登录器：
>
> ```bash
> sudo systemctl disable --now sddm      # 或 gdm / lightdm / plasmalogin
> sudo systemctl enable  --now lingmo-dm
> ```

## 包清单

43 个包，顺序即依赖顺序。上游是 39 个独立仓库，这里按仓库一对一拆，
外加 `lzfse`（见下）和随桌面一起安装的第三方文件管理器 `arke`。

| 包 | 说明 |
|---|---|
| `lzfse` | Arch 官方仓库没有，`lingmo-filemanager` 又要链它，只能自带 |
| `cadence` | 动画时序库，header-only |
| `lingmo-graphics` | CSS 风格主题引擎与参考控件 |
| `lingmo-sdk` | 桌面 SDK，**从源码编 Skia**，最慢的一个 |
| `lingmo-framework` | 会话服务框架 |
| `lingmo-qt-plugins` | Qt 平台主题插件 |
| `lingmo-core` | 会话后端 |
| `lingmo-aurora` | Wayland 合成器（窗口管理、shell） |
| `lingmo-dm` | 自带登录器 |
| `lingmo-cursor-themes` / `-systemicons` / `-icon-theme` / `-wallpapers` | 主题与壁纸 |
| `lingmo-plymouth` / `-grub-config` | 启动画面与 GRUB 主题 |
| `lingmo-filemanager` / `-terminal` / `-settings` / `-system-monitor` / `-text-editor` / `-video-player` / `-calendar` / `-calculator` / `-clock` / `-photos` / `-search` / `-archive-manager` / `-reminders` / `-image-viewer` / `-image-writer` / `-disk-manager` / `-font-viewer` / `-music-player` / `-package-installer` / `-wine` / `-appstore` / `-initial-setup` / `-installer` | 应用 |
| `xdg-desktop-portal-lingmo` | 文件选择框、截图、屏幕共享 |
| `lingmo-computer-use` | MCP server，agent 操控桌面（Rust） |
| `arke` | 第三方文件管理器（Koimsurai/Arke，Rust + GPUI），随桌面一起安装 |
| `lingmo-desktop` | 元包，装它等于装整套 |

## 构建

在 Arch 容器里跑，不需要特权，也不需要本机装 Arch：

```bash
mkdir -p out
docker run --rm -v "$PWD":/src -v "$PWD/out":/out -w /src \
  archlinux:latest bash -c \
  "pacman -Sy --noconfirm --needed archlinux-keyring && bash /src/ci/build-packages.sh"
```

产物在 `out/repo`：`.pkg.tar.zst` 加 `lingmo-local.db.tar.zst`，已经是一个可直接
`Server = file://...` 或丢到任意静态空间的 pacman 仓库。

只构建某几个包（前提是它们的依赖已经在 `out/repo` 里）：

```bash
ci/build-packages.sh lingmo-calculator
```

GitHub Actions 里也是同一套：`build packages` 工作流手动触发，产物作为 artifact
上传并发布到 GitHub Pages。没有配 push 触发——一次全量要编 Skia，约一小时。

```bash
gh workflow run "build packages" -f packages=""            # 全量
gh workflow run "build packages" -f packages="cadence lingmo-graphics"
```

**编译只应该在 Actions 里做。** Skia 的源码在 `skia.googlesource.com`，国内网络
基本连不上；本地或国内 VM 上跑 `makepkg` 会卡在 `prepare()` 拉源码这一步，就算
能拉下来，一核 1 GB 的机器也编不动。本地唯一值得做的是 `makepkg --printsrcinfo`
这类静态校验，真正的编译交给 runner（4 核 16 GB，到 googlesource 是直连）。

## 故障排查

**安装时报 `target not found`**

仓库没加对。检查 `/etc/pacman.conf` 里的 `[lingmo-arch]` 段，`Server` 行的 URL
是不是 `https://a80815213.github.io/lingmo-arch`（结尾**不要**带 `/$arch`），
然后 `sudo pacman -Syy`。

**登录界面看不到 Lingmo**

会话文件没装或没注册：

```bash
ls /usr/share/wayland-sessions/ | grep -i lingmo
ls /usr/share/xsessions/ | grep -i lingmo
```

**选了 Lingmo 后黑屏，只有左上角光标在闪**

先看会话日志：

```bash
cat ~/.local/share/sddm/wayland-session.log      # 或 plasmalogin 的
```

如果日志末尾是 `No DRM devices found`，是合成器没枚举到显卡。Hyper-V 上
`hyperv_drm` 是 VMBus 设备，不在 PCI 总线上，`drmGetDevices2()` 对它返回 0 个
设备——这一点和 Cutefish 是同一个上游问题，如果遇到需要在 `lingmo-aurora`
里加同样的兜底（扫描 `/dev/dri/card*`）。

**换成 `lingmo-dm` 后黑屏**

`lingmo-dm` 的登录界面不在 logind 会话里，只能通过 `seatd` 打开显卡。确认：

```bash
systemctl is-active seatd
getent group seat
journalctl -u lingmo-dm -n 50 -b
```

**桌面能进但应用打不开**

```bash
journalctl --user -n 50
pgrep -af lingmo-framework
```

## 签名状态

GPG 主密钥 `AB61722761CB158D6EA2B979C44206C1C1D0386D`，CI 构建时在容器内用
`gpg --detach-sign` 为每个 `.pkg.tar.zst` 生成 `.sig`。公钥发布在仓库根目录
（`lingmo-key.asc`）和源码树（`ci/lingmo-key.asc`），**不在任何 keyserver 上**。

## 与上游的关系

本仓库只做打包，不改上游源码。所有包的 `source` 都 pin 到
`github.com/LingmoOS/<repo>` 的具体 commit，`pkgver` 里的 `r<sha>` 就是那个
commit 的前 8 位。`.github/workflows/bump-pins.yml` 每天自动检查上游并更新
`#commit=` 与 `pkgver`；`arke` 则跟随 `Koimsurai/Arke` 最新一个带 Linux
包的 release 资产（版本、下载地址、sha256 一并更新）。

## 待办

- [ ] 首次全量构建跑通（Skia 编译是主要耗时）
- [ ] AUR 引导包 `lingmo-arch-repo` 发布到 AUR
- [ ] Hyper-V / VMBus 下 `lingmo-aurora` 的 DRM 枚举兜底（如需要）
- [ ] `lingmo-installer` 依赖 KF6 + kpmcore，确认 Arch 侧依赖齐全

## 许可

各包跟随上游。打包脚本本身 MIT。
