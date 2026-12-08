# AUR 引导包

这里放的是**发布到 AUR 的引导包**，不是桌面本身。

## 为什么是引导包

把 40 个包全发到 AUR，意味着用户 `yay -S lingmo-desktop` 之后要在本地
**编译 Skia**（`lingmo-sdk` 依赖它，约 30–40 分钟），外加其余 30 多个 CMake
工程。而 AUR 上还可能有同名包冲突。

引导包把这件事反过来：AUR 上只放一个 `arch=any` 的小包，它负责把仓库和公钥
配置好，真正的桌面从本项目的二进制仓库安装。用户不编译、不编辑
`/etc/pacman.conf`、不碰 `pacman-key`。

这就是 `archlinuxcn-keyring`、`chaotic-keyring` 的模式。

## 用户视角

```bash
yay -S lingmo-arch-repo                                   # 几秒，无编译
sudo pacman -Syy && sudo pacman -S lingmo-desktop         # 普通二进制安装
```

## 发布（维护者一次性操作）

### 1. 注册 AUR 账号并加 SSH key

1. 在 <https://aur.archlinux.org/register> 注册
2. 生成密钥：`ssh-keygen -t ed25519 -f ~/.ssh/aur -C "aur@$(hostname)"`
3. 把 `~/.ssh/aur.pub` 贴到 <https://aur.archlinux.org/account> 的
   **SSH Public Key** 栏
4. `~/.ssh/config`：

   ```
   Host aur.archlinux.org
       User aur
       IdentityFile ~/.ssh/aur
       IdentitiesOnly yes
   ```

5. 验证：`ssh aur@aur.archlinux.org help`

### 2. 首次推送

AUR 仓库在首次 push 时自动创建。

```bash
cd aur/lingmo-arch-repo
git init -b master
git remote add aur ssh://aur@aur.archlinux.org/lingmo-arch-repo.git
git add PKGBUILD lingmo-arch-repo.install .SRCINFO
git commit -m "Initial import: lingmo-arch repository bootstrap"
git push aur master
```

### 3. 后续升级

改完 `PKGBUILD` 必须重新生成 `.SRCINFO`：

```bash
makepkg --printsrcinfo > .SRCINFO
git add PKGBUILD .SRCINFO
git commit -m "bump pkgver"
git push aur master
```

## 什么时候需要重新发版

| 变更 | 是否要动 AUR |
|---|---|
| 桌面包出新版本 | **不用**，仓库里的包自动可见 |
| 公钥轮换 | 要：更新 `source` 的 sha256sums 和 `pkgver` |
| 仓库地址变化 | 要：改 `install` 脚本里的 `_repo_url` |
| 只改提示文案 | 要：pkgrel+1 |

日常的桌面更新**完全不碰 AUR**——CI 构建完推到 gh-pages，用户 `pacman -Syu`
就升级了。

## 校验

```bash
cd aur/lingmo-arch-repo
namcap PKGBUILD
makepkg --printsrcinfo | diff - .SRCINFO    # 无输出才推
```
