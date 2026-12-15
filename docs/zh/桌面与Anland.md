[文档目录](README.md) · [项目主页](../../README.md)

# 桌面启动与 Anland Wayland

## 桌面自动启动

启用 `desktop_autostart` 后，RootFS 会安装 `desktop-session.service`。它以 UID 1000 的普通用户运行，并读取 `/etc/droidspaces-desktop.conf` 选择会话。

使用 `enable_mesa=true` 构建的 Fedora 与 Debian 13 KDE + Anland Wayland 镜像会安装 MediaTek Mali/libhybris 用户态，并改用 `plasma-mali@<用户>.service`。该服务用 Mali EGL 驱动运行 `startplasma-wayland`，并为 KWin 启动的子进程提供 zink 客户端环境。只有开启桌面自启动时才会启用该服务；否则可手动运行 `sudo systemctl start plasma-mali@<用户>`。其他桌面、其他发行版和非 Mali 构建仍使用 `desktop-session.service`。

| 桌面与后端 | 手动启动命令 |
| --- | --- |
| KDE + X11（Fedora 45 与 Arch 不支持） | `DISPLAY=:5 startplasma-x11` |
| KDE + Anland Wayland | Fedora/Debian 的 Mali 镜像使用 `sudo systemctl start plasma-mali@<用户>`，其他镜像使用 `startplasma-wayland` |
| KDE Mobile + Anland Wayland | `startplasmamobile` |
| GNOME + Anland Wayland | `gnome-session --session=gnome` |
| Anland Next | `/usr/bin/anland-session` |
| Niri | `/usr/bin/niri-anland` |
| Hyprland | `/usr/bin/hyprland-anland` |
| Mango | `/usr/bin/mango-anland` |
| Denial | `/usr/bin/denial-anland` |

服务在桌面异常退出后等待 2 秒重启；60 秒内连续失败超过 5 次会暂停重试。正常退出不会触发重启。

### X11

X11 桌面使用 `DISPLAY=:5`，需要在 Android 端安装并启动 Termux:X11。若关闭自动启动，可在容器内运行：

```bash
startplasma-x11
```

### Wayland 和 Anland 宿主端配置

Anland Wayland 支持 Debian 13、Ubuntu 26、Fedora 43/44/45 和 Arch。Fedora 45 与 Arch 的 KDE 仅使用 Anland Wayland；KDE 使用 patched KWin/Xwayland，GNOME 使用 patched Mutter。GNOME 在这些发行版上安装完整桌面和基础应用。Niri、Hyprland、Mango、Denial 提供轻量会话、终端、XDG portal、音频和字体，用户可自行添加桌面应用。它们的 ARM64 包由 [`droidspaces-package`](https://github.com/Goldzxcbug/droidspaces-package) 发布，RootFS 构建时从对应 Release 安装。

Fedora 与 Debian 13 的 KDE + Anland Wayland 镜像在 `enable_mesa=true` 时属于 MediaTek Mali 变体。RootFS 使用自身 glibc 编译 libhybris，并依赖设备现有的 Mali kbase 驱动；同时从固定的 `lfdevs/mesa-for-android-container` 源码重新编译 Mesa 的 `libgallium`，加入 zink 虚拟描述符回退（`ZINK_DEBUG=dummydes`），因为 Mali r49 缺少 `VK_EXT_robustness2` `nullDescriptor`，未打补丁的 Mesa 会退回 llvmpipe。Droidspaces 的 GPU 模式需要向容器暴露 `/dev/mali0`、`/dev/dri`、`/dev/dma_heap`、`/vendor`、`/system`、`/system_ext`、`/apex`、`/dev/__properties__` 和 `/dev/socket`；RootFS 的 `container.config` 会为 Anland + GPU 构建预填这些 bind mounts。使用 CLI 启动时需通过 `-B` 显式添加，单用 `--gpu` 不会挂载 `/vendor`。Anland socket 挂载到 `/run/display.sock`。RootFS 不包含、也不刷写内核镜像或内核模块。`vgem` 仍由宿主加载并为容器提供渲染节点，因此只要内核和 GPU 固件不变，换 ROM 不需要重新构建这套用户态。

在 Android 设备上完成以下准备：

1. 从 [Anland Releases](https://github.com/superturtlee/anland/releases) 下载并安装设备对应的 `virtual-drm-daemon.zip`，按该项目说明刷入并重启设备。
2. 从同一 Release 下载并安装 `app-debug.apk`。
3. 在 Droidspaces 容器设置中开启硬件访问。
4. 为容器启用特权模式，并开启 `nocaps`、`noseccomp`。
5. 按设备策略配置 SELinux；可启用宽容模式，或只允许 Anland 显示服务访问所需的 socket。
6. 在高级选项中添加绑定挂载：

   ```text
   /data/local/tmp/display_daemon.sock -> /run/display.sock
   ```

启动容器并以普通用户登录。KDE 可手动运行 `startplasma-wayland`；KDE Mobile 使用 `startplasmamobile`；GNOME 使用 `gnome-session --session=gnome`。

### Fcitx5 输入法

构建时开启 `enable_srf` 即可安装 Fcitx5。中文环境会预设拼音，进入桌面后在输入框按 `Ctrl+Space` 切换。Wayland 会话中的 GTK3/4 和较新的 Qt6 应用优先使用 Wayland 输入协议，XWayland 应用通过 XIM 或 GTK、Qt 输入法模块接入同一个 Fcitx5 实例。Anland Next 的原生 GTK、Qt 应用使用 Fcitx5 模块。

Wayland 镜像中的 Chrome 默认走 Wayland 输入法。要验证 XWayland 路径，退出已打开的 Chrome，再运行 `google-chrome --ozone-platform=x11`，在地址栏测试拼音。也可以使用 `GDK_BACKEND=x11` 或 `QT_QPA_PLATFORM=xcb` 分别启动 GTK 或 Qt 应用进行验证。

### 安装或更新 Anland 桌面组件

构建时会自动获取匹配包。若要在已运行的 ARM64 RootFS 中单独安装，可在容器内执行：

```bash
sudo install-anland-kde
```

GNOME 安装器可在 Debian 13、Ubuntu 26、Fedora 43/44/45 与 Arch Linux ARM 上使用：

```bash
sudo install-anland-gnome
```

安装器选项、下载源和校验方式见[脚本说明](../../scripts/README.md#anland-kde-安装器)。
