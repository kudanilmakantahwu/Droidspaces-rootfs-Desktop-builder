# MediaTek Mali userland for KDE on Anland

These files are installed into the Fedora and Debian 13 `KDE + anland-wayland`
RootFS when `enable_mesa=true`. The build runs `install-mali-kde.sh` from
`/usr/local/share/mali-hybris` and produces `/opt/hy`; no kernel image or kernel
module is built here.

## What gets installed

| Path | Purpose |
| --- | --- |
| `/opt/hy/inst/lib` | libhybris build for the host glibc (patched at commit below) |
| `/opt/hy/inst/lib/libhybris` | Android linker modules and EGL/Vulkan platform plugins |
| `/opt/hy/android/libui_compat_layer.so` | gralloc4/AHardwareBuffer shim loaded by the Android linker |
| `/opt/hy/bin/kwin_wayland` | KWin wrapper that runs KWin on Mali EGL instead of the zink client stack |
| `/opt/hy/bin/scrubenv.so` | gives processes started by KWin the zink client environment |
| `/opt/hy/bin/vkstub.so` | prevents KWin's BIND_NOW relocations from entering hybris Vulkan IFUNCs |
| `/opt/hy/etc/mali-gpu.env` | client environment (`zink` on hybris Vulkan, dummy descriptors, paths, Mali quirks) |
| `/opt/hy/vk` | hybris Vulkan/OpenCL shims exposed to the client stack |
| `/etc/systemd/system/plasma-mali@.service` | KDE session unit; enabled only when desktop autostart is on |
| `/usr/local/libexec/plasma-default-scale` | one-time per-user Plasma output scale setter (250 %) |
| `/etc/xdg/autostart/plasma-default-scale.desktop` | starts the scale setter inside the Plasma session |

The image keeps the Mesa 27 release asset installed by `install-mesa --1`, but
replaces its `libgallium` with a patched build. KWin uses the Mali vendor EGL
blob through libhybris; clients use Mesa zink on the Mali Vulkan driver. Mali
r49 lacks `VK_EXT_robustness2` `nullDescriptor`, so unpatched Mesa 25.2+ refuses
zink and falls back to llvmpipe. The build therefore compiles
`lfdevs/mesa-for-android-container` with `mesa-zink-dummy-descriptors.patch`,
which restores the dummy-descriptor fallback selected by `ZINK_DEBUG=dummydes`.
`/etc/environment` is scrubbed of the Adreno/KGSL defaults written by the generic
Mesa step, and login shells get the Anland variables instead.

The first login applies a 250 % Plasma output scale through `kscreen-doctor`
(the Anland output is discovered, so custom resolutions still work). The
marker `~/.config/.plasma-default-scale-250` records that the default was
applied, so a later scale chosen in System Settings is preserved. Delete the
marker to apply the 250 % default again.

## On-screen keyboard

KDE Plasma Wayland uses Maliit through KWin's input-method interface. The
Debian, Ubuntu and Fedora KDE package sets install `maliit-keyboard`, and the
generated `kwinrc` selects it:

```
[Wayland]
InputMethod=/usr/share/applications/com.github.maliit.keyboard.desktop
```

`/opt/hy/etc/mali-gpu.env` also sets `KWIN_IM_SHOW_ALWAYS=1`. Anland exposes no
hardware keyboard, so without this KWin keeps the virtual keyboard disabled
even when the lock screen or an application requests text input. With the
variable set, Maliit appears on text focus and on the lock screen. Remove the
variable only if the image should not offer an on-screen keyboard.

## Build inputs

- libhybris: `ravindu644/libhybris` `feature/mali-desktop` pinned to
  `b56db802dcc4ddb6f3e14941572ce372b44872f5`, plus
  `libhybris-mali.patch` (EGL GBM platform fallback, `aligned_alloc`,
  allocation-free legacy property parsing, and `libstdc++` linker flags for
  Fedora's libhybris Android linker modules).
- Android headers: `Halium/android-headers` `herrie/halium-14.0` pinned to
  `89db8ba815097af8a9c7650d2d5eefb378248839`.
- Patched Mesa: `lfdevs/mesa-for-android-container` commit
  `406c855703729224ee9eb2cbe9334f687167f99d` (tarball SHA-256
  `00cf67dfb00b2b070322ab515eeef07b1cd1175dbad491304a6ecf1055ac9b61`) plus
  `mesa-zink-dummy-descriptors.patch`, built with the lfdevs Meson options and
  installed as the release asset's `libgallium-27.0.0-devel.so`. Mesa requires
  wayland-protocols >= 1.50, so the installer keeps the 1.50 headers, XML, and
  pkg-config file extracted by `install-mesa --1` instead of reinstalling the
  older distro package over them.
- `compat.h` makes the AOSP `_Nonnull`/`_Nullable` annotations compile with gcc.
- `libui_compat_layer.so` is prebuilt from `ui_compat_ahb.c` with the NDK; the
  source is included for audit. It is loaded on the Android side, so it cannot
  be replaced by a glibc build.

The commits, Mesa patch choice, and autostart setting are recorded in
`/opt/hy/etc/mali-build-info`.

The KWin wrapper, client environment, and `ui_compat_ahb.c` are adapted from
[`misaka5202/Droidspaces-anland6-rootfs`](https://github.com/misaka5202/Droidspaces-anland6-rootfs).

## Runtime assumptions

Droidspaces must provide the Android GPU stack to the container:

- `enable_anland=1` and `enable_gpu_mode=1`
- bind mounts for `/dev/mali0` (through GPU mode), `/dev/dri`, `/dev/dma_heap`,
  `/vendor`, `/system`, `/system_ext`, `/apex`, `/dev/__properties__`, and
  `/dev/socket`
- the Anland socket mounted at `/run/display.sock`

The generated `container.config` prefills these bind mounts for Anland + GPU
builds. When starting such a container manually with the `droidspaces` CLI,
pass the same paths with `-B`; `--gpu` alone only adds the device nodes.

The `plasma-mali@<user>.service` unit starts `startplasma-wayland` in a logind
session. It waits for `/run/display.sock`, refreshes `/opt/hy/libexec/kwin_wayland`
after a KWin upgrade, and terminates the user's sessions on stop. With desktop
autostart disabled the unit is installed but no `*.wants` link is created.

The kernel side is the device's existing Mali kbase driver. The setup does not
flash `Image` and does not depend on a ROM-specific kernel patch. `vgem` remains
the render node the container exposes to KWin and Anland; it is loaded on the
host, not by this RootFS.
