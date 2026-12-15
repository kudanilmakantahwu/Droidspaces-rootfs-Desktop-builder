#!/usr/bin/env bash
# Build and install the MediaTek Mali + libhybris userland used by the KDE
# Anland session. Run inside the rootfs during the image build:
#
#   install-mali-kde.sh niravelle true
#
# The resulting image expects the Droidspaces container to expose the Android
# GPU stack (/dev/mali0, /dev/dri, /dev/dma_heap, /vendor, /system,
# /system_ext, /apex and /dev/__properties__). Droidspaces adds those bind
# mounts when GPU mode and Anland are enabled; no kernel change is required.
set -euo pipefail

USERNAME="${1:-niravelle}"
AUTOSTART="${2:-false}"
HY_ROOT="${HY_ROOT:-/opt/hy}"
ASSETS="${MALI_ASSETS:-/usr/local/share/mali-hybris}"
LIBHYBRIS_COMMIT="${LIBHYBRIS_COMMIT:-b56db802dcc4ddb6f3e14941572ce372b44872f5}"
LIBHYBRIS_BRANCH="${LIBHYBRIS_BRANCH:-feature/mali-desktop}"
ANDROID_HEADERS_BRANCH="${ANDROID_HEADERS_BRANCH:-herrie/halium-14.0}"
ANDROID_HEADERS_COMMIT="${ANDROID_HEADERS_COMMIT:-89db8ba815097af8a9c7650d2d5eefb378248839}"
MESA_SOURCE_COMMIT="${MESA_SOURCE_COMMIT:-406c855703729224ee9eb2cbe9334f687167f99d}"
MESA_SOURCE_URL="${MESA_SOURCE_URL:-https://github.com/lfdevs/mesa-for-android-container/archive/${MESA_SOURCE_COMMIT}.tar.gz}"
MESA_SOURCE_SHA256="${MESA_SOURCE_SHA256:-00cf67dfb00b2b070322ab515eeef07b1cd1175dbad491304a6ecf1055ac9b61}"
MESA_LIBGALLIUM="${MESA_LIBGALLIUM:-libgallium-27.0.0-devel.so}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
MESA_PATCHED=false
MESA_WORK=""

log() { printf '%s\n' "--> $*"; }
die() { printf 'install-mali-kde: %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "run as root"
[[ -r /etc/droidspaces-desktop.conf ]] || die "missing /etc/droidspaces-desktop.conf"
# shellcheck disable=SC1091
source /etc/droidspaces-desktop.conf
[[ "${DESKTOP:-}" == kde ]] || die "only DESKTOP=kde is supported (found ${DESKTOP:-unset})"
[[ "${DISPLAY_BACKEND:-}" == anland-wayland ]] || \
    die "only anland-wayland is supported (found ${DISPLAY_BACKEND:-unset})"
case "$AUTOSTART" in true|false) ;; *) die "autostart must be true or false" ;; esac
getent passwd "$USERNAME" >/dev/null || die "user $USERNAME does not exist"
[[ -f "$ASSETS/libhybris-mali.patch" ]] || die "missing Mali assets in $ASSETS"

install_build_deps() {
    log "installing build dependencies"
    export DEBIAN_FRONTEND=noninteractive
    # install-mesa extracts the Mesa release asset's wayland-protocols 1.50
    # headers, XML and pkg-config file over the distro package. Installing the
    # distro package again would overwrite that pc with an older version and
    # make Mesa's >= 1.50 requirement fail with --wrap-mode=nodownload.
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update
        apt-get install -y --no-install-recommends \
            build-essential autoconf automake autopoint libtool pkg-config git ca-certificates \
            libwayland-dev libwayland-egl-backend-dev \
            libdrm-dev libvulkan-dev libgbm-dev
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y --setopt=install_weak_deps=False \
            autoconf automake libtool pkgconf-pkg-config gcc gcc-c++ make git ca-certificates \
            gettext gettext-devel wayland-devel \
            libdrm-devel vulkan-headers
        # install-mesa holds mesa* with a dnf exclude; the build still needs
        # the gbm headers and link for libhybris. The matching runtime package
        # is already installed, so this only adds the -devel files. Fedora 43
        # uses dnf5, which rejects the old --disableexcludes=all flag; its
        # config equivalent is disable_excludes=*.
        dnf install -y --setopt=install_weak_deps=False --setopt=disable_excludes='*' \
            mesa-libgbm-devel
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm
        pacman -S --noconfirm --needed \
            base-devel git ca-certificates gettext wayland wayland-protocols \
            libglvnd libdrm mesa vulkan-headers
    else
        die "unsupported package manager"
    fi
}

fetch_repo() {
    local dir="$1" url="$2" ref="$3" commit="$4"
    if [[ ! -d "$dir/.git" ]]; then
        git init -q "$dir"
        git -C "$dir" remote add origin "$url"
    fi
    # Fetch the pinned commit directly so a moved or deleted branch cannot
    # change the build; fall back to the branch if the server refuses a SHA.
    if ! git -C "$dir" fetch --depth 1 origin "$commit"; then
        git -C "$dir" fetch origin "$ref"
    fi
    git -C "$dir" checkout --detach "$commit"
    git -C "$dir" reset --hard
}

fetch_sources() {
    log "fetching libhybris and Android headers"
    mkdir -p "$HY_ROOT"
    fetch_repo "$HY_ROOT/android-headers" https://github.com/Halium/android-headers \
        "$ANDROID_HEADERS_BRANCH" "$ANDROID_HEADERS_COMMIT"
    fetch_repo "$HY_ROOT/dhy" https://github.com/ravindu644/libhybris \
        "$LIBHYBRIS_BRANCH" "$LIBHYBRIS_COMMIT"
}

patch_sources() {
    if grep -q 'EGL_KHR_platform_gbm' "$HY_ROOT/dhy/hybris/egl/egl.c"; then
        log "libhybris already patched"
        return 0
    fi
    log "applying libhybris Mali/Anland patches"
    git -C "$HY_ROOT/dhy" apply --whitespace=nowarn "$ASSETS/libhybris-mali.patch"
}

copy_shared_objects() {
    # `make install` can stop early in tests/ on newer toolchains, after the
    # core libraries were built. Fill in only the files it did not produce:
    # its installed objects are relinked with the final RUNPATH, while the
    # build-tree copies still point at /opt/hy/dhy and use libtool's `...T`
    # names. Never overwrite the installed tree.
    local src base dest target
    install -d -m 0755 "$HY_ROOT/inst/lib" "$HY_ROOT/inst/lib/libhybris/linker"

    dest_for() {
        local name="$1"
        case "$name" in
            *.so*T) name="${name%T}" ;;
        esac
        case "$name" in
            eglplatform_*.so|vulkanplatform_*.so)
                printf '%s/libhybris/%s\n' "$HY_ROOT/inst/lib" "$name" ;;
            lib*.so|lib*.so.*)
                printf '%s/%s\n' "$HY_ROOT/inst/lib" "$name" ;;
        esac
    }

    # Real objects first. Prefer the relinked non-T object when both exist.
    while IFS= read -r -d '' src; do
        base="${src##*/}"
        if [[ "$base" == *.so*T && -e "${src%T}" ]]; then
            continue
        fi
        dest="$(dest_for "$base")"
        [[ -n "$dest" ]] || continue
        [[ -e "$dest" || -L "$dest" ]] && continue
        cp -a "$src" "$dest"
    done < <(find "$HY_ROOT/dhy/hybris" -path '*/tests/*' -prune -o \
                 -path '*/.libs/*' -type f \
                 \( -name '*.so' -o -name '*.so.*' -o -name '*.soT' \) -print0)

    # Versioned names and the unversioned development links.
    while IFS= read -r -d '' src; do
        base="${src##*/}"
        dest="$(dest_for "$base")"
        [[ -n "$dest" ]] || continue
        [[ -e "$dest" || -L "$dest" ]] && continue
        target="$(basename "$(readlink "$src")")"
        target="$(dest_for "$target")"
        [[ -n "$target" && -e "$target" ]] || continue
        ln -sfn "${target##*/}" "$dest"
    done < <(find "$HY_ROOT/dhy/hybris" -path '*/tests/*' -prune -o \
                 -path '*/.libs/*' -type l \
                 \( -name '*.so' -o -name '*.so.*' \) -print0)

    for src in "$HY_ROOT"/dhy/hybris/common/mm/.libs/mm.so \
               "$HY_ROOT"/dhy/hybris/common/n/.libs/n.so \
               "$HY_ROOT"/dhy/hybris/common/o/.libs/o.so \
               "$HY_ROOT"/dhy/hybris/common/q/.libs/q.so; do
        [[ -e "$src" ]] || continue
        dest="$HY_ROOT/inst/lib/libhybris/linker/${src##*/}"
        [[ -e "$dest" || -L "$dest" ]] && continue
        cp -a "$src" "$dest"
    done
}

build_libhybris() {
    log "building libhybris (this can take several minutes)"
    install -m 0644 "$ASSETS/compat.h" "$HY_ROOT/compat.h"
    cd "$HY_ROOT/dhy/hybris"
    NOCONFIGURE=1 ./autogen.sh
    CFLAGS="-O1 -g -DDEBUG -include $HY_ROOT/compat.h" \
    CXXFLAGS="-O1 -g -DDEBUG -include $HY_ROOT/compat.h" \
        ./configure \
            --prefix="$HY_ROOT/inst" \
            --enable-arch=arm64 \
            --enable-wayland \
            --enable-lindroid-drm \
            --enable-mali-quirks \
            --enable-debug \
            --enable-property-cache=no \
            --with-android-headers="$HY_ROOT/android-headers" \
            --with-default-hybris-ld-library-path=/vendor/lib64/egl:/vendor/lib64:/system/lib64:/system_ext/lib64:/apex/com.android.vndk.v33/lib64:/apex/com.android.vndk.v34/lib64:/apex/com.android.vndk.v35/lib64:/apex/com.android.vndk.v36/lib64

    make -k -j"$JOBS" || true
    make -k install || true
    copy_shared_objects

    [[ -e "$HY_ROOT/inst/lib/libEGL.so.1.0.0" ]] || die "libhybris build did not produce libEGL"
    [[ -e "$HY_ROOT/inst/lib/libhybris-common.so.1.0.0" ]] || die "missing libhybris-common"
    [[ -e "$HY_ROOT/inst/lib/libhybris/linker/q.so" ]] || die "missing the Android 9+ linker"
    [[ -e "$HY_ROOT/inst/lib/libhybris/eglplatform_wayland.so" ]] || \
        die "missing the Wayland EGL platform"
    [[ -e "$HY_ROOT/inst/lib/libhybris/vulkanplatform_wayland.so" ]] || \
        die "missing the Wayland Vulkan platform"
}

install_mesa_build_deps() {
    log "installing Mesa build dependencies"
    export DEBIAN_FRONTEND=noninteractive
    if command -v apt-get >/dev/null 2>&1; then
        apt-get install -y --no-install-recommends \
            meson ninja-build python3-mako python3-yaml python3-packaging \
            llvm-dev libelf-dev libexpat1-dev zlib1g-dev libzstd-dev \
            libsensors-dev bison flex glslang-tools spirv-tools \
            libx11-dev libxext-dev libxcb1-dev libxcb-shm0-dev libxcb-dri2-0-dev \
            libxcb-dri3-dev libxcb-present-dev libxcb-sync-dev libxcb-xfixes0-dev \
            libxshmfence-dev libxrandr-dev libxfixes-dev libxxf86vm-dev \
            libx11-xcb-dev libxcb-randr0-dev libxcb-glx0-dev libva-dev \
            libglvnd-dev cmake
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y --setopt=install_weak_deps=False \
            meson ninja-build python3-mako python3-pyyaml python3-packaging \
            llvm-devel elfutils-libelf-devel expat-devel zlib-ng-compat-devel libzstd-devel \
            lm_sensors-devel bison flex glslang spirv-tools-devel cmake \
            libX11-devel libXext-devel libXdamage-devel libXfixes-devel libXrandr-devel \
            libXxf86vm-devel xorg-x11-proto-devel libxcb-devel libxshmfence-devel \
            libva-devel libglvnd-devel
    else
        die "unsupported package manager for the Mesa build"
    fi
}

build_patched_mesa() {
    log "building patched Mesa zink (dummy descriptors for Mali r49)"
    local patch="$ASSETS/mesa-zink-dummy-descriptors.patch"
    [[ -f "$patch" ]] || die "missing $patch"
    local existing libdir soname version work target candidate dir
    existing=""
    for dir in /usr/lib /usr/lib64; do
        [[ -d "$dir" ]] || continue
        while IFS= read -r candidate; do
            [[ -f "$candidate" && ! -L "$candidate" ]] || continue
            [[ -z "$existing" ]] || \
                die "multiple installed $MESA_LIBGALLIUM files: $existing and $candidate"
            existing="$candidate"
        done < <(find "$dir" -maxdepth 2 -type f -name "$MESA_LIBGALLIUM" \
            2>/dev/null || true)
    done
    [[ -n "$existing" ]] || \
        die "installed Mesa $MESA_LIBGALLIUM not found (run install-mesa first)"
    libdir="${existing%/*}"
    soname="$MESA_LIBGALLIUM"

    local wl_version
    wl_version="$(pkg-config --modversion wayland-protocols 2>/dev/null || true)"
    pkg-config --atleast-version=1.50 wayland-protocols || \
        die "Mesa needs wayland-protocols >= 1.50 (found ${wl_version:-none}); the install-mesa release asset must provide it"

    work="$(mktemp -d -t mali-mesa.XXXXXXXX)" || die "cannot create Mesa build directory"
    MESA_WORK="$work"
    mkdir -p "$work/src"
    log "downloading Mesa source (lfdevs/mesa-for-android-container ${MESA_SOURCE_COMMIT:0:12})"
    curl -fsSL --retry 3 --connect-timeout 30 -o "$work/mesa.tar.gz" "$MESA_SOURCE_URL" || \
        die "failed to download Mesa source"
    printf '%s  %s\n' "$MESA_SOURCE_SHA256" "$work/mesa.tar.gz" | sha256sum -c - >/dev/null || \
        die "Mesa source checksum mismatch"
    tar -xzf "$work/mesa.tar.gz" -C "$work/src" --strip-components=1
    (
        cd "$work/src"
        git apply --whitespace=nowarn "$patch"
    ) || die "failed to apply the Mesa zink patch"

    version="$(sed -n '/^[[:space:]]*[^[:space:]]/{p;q}' "$work/src/VERSION")"
    [[ "libgallium-$version.so" == "$soname" ]] || \
        die "Mesa source version $version does not match installed $soname"

    # Keep the lfdevs/Arch Meson options so the replacement has the same ABI
    # and dependencies as the release asset installed by install-mesa.
    meson setup "$work/build" "$work/src" \
        --prefix=/usr \
        --wrap-mode=nodownload \
        -Dplatforms=x11,wayland \
        -Dgallium-drivers=freedreno,zink,virgl,llvmpipe \
        -Dgallium-va=enabled \
        -Dtermux-va-bridge=enabled \
        -Dtermux-va-wayland-shim=enabled \
        -Dvideo-codecs=all \
        -Dgallium-mediafoundation=disabled \
        -Dvulkan-drivers=freedreno \
        -Dvulkan-layers= \
        -Degl=enabled \
        -Dgles2=enabled \
        -Dglvnd=enabled \
        -Dglx=dri \
        -Dlibunwind=disabled \
        -Dintel-rt=disabled \
        -Dmicrosoft-clc=disabled \
        -Dvalgrind=disabled \
        -Dgles1=disabled \
        -Dfreedreno-kmds=kgsl \
        -Dbuildtype=release
    ninja -C "$work/build" -j"$JOBS" "src/gallium/targets/dri/$soname"
    target="$work/build/src/gallium/targets/dri/$soname"
    [[ -f "$target" ]] || die "patched Mesa build did not produce $soname"
    strip --strip-unneeded "$target"
    grep -aq 'dummydes' "$target" || die "patched Mesa library lacks the dummydes fallback"
    readelf -d "$target" | grep -q "Library soname: \[$soname\]" || \
        die "patched Mesa SONAME does not match $soname"
    install -m 0755 "$target" "$existing"
    cleanup_mesa_work
    MESA_PATCHED=true
    log "installed patched Mesa libgallium into $libdir"
}

install_runtime() {
    log "installing runtime files"
    install -d -m 0755 \
        "$HY_ROOT/android" "$HY_ROOT/bin" "$HY_ROOT/etc" "$HY_ROOT/vk" "$HY_ROOT/libexec"

    install -m 0644 "$ASSETS/libui_compat_layer.so" "$HY_ROOT/android/libui_compat_layer.so"
    install -m 0644 "$ASSETS/mali-gpu.env" "$HY_ROOT/etc/mali-gpu.env"
    install -m 0755 "$ASSETS/kwin_wayland" "$HY_ROOT/bin/kwin_wayland"
    install -m 0755 /usr/bin/kwin_wayland "$HY_ROOT/libexec/kwin_wayland"

    "${CC:-gcc}" -shared -fPIC -O2 -o "$HY_ROOT/bin/scrubenv.so" "$ASSETS/scrubenv.c"
    "${CC:-gcc}" -shared -fPIC -O2 -o "$HY_ROOT/bin/vkstub.so" "$ASSETS/vkstub.c"

    # Keep Mesa's EGL/GL as the client stack, but expose only the hybris
    # Vulkan/OpenCL shims through /opt/hy/vk.
    local lib
    for lib in libvulkan.so.1 libOpenCL.so.1 libandroid-properties.so.1 \
               libhardware.so.2 libhybris-common.so.1; do
        [[ -e "$HY_ROOT/inst/lib/$lib" ]] && ln -sfn "$HY_ROOT/inst/lib/$lib" "$HY_ROOT/vk/$lib"
    done
    ln -sfn libvulkan.so.1 "$HY_ROOT/vk/libvulkan.so"
    ln -sfn libOpenCL.so.1 "$HY_ROOT/vk/libOpenCL.so"

    install -m 0644 "$ASSETS/plasma-mali@.service" /etc/systemd/system/plasma-mali@.service

    # The generic builder enables desktop-session.service for autostart. The
    # Mali image uses the instance service instead so the KWin wrapper and the
    # client environment are applied to a real logind session.
    find /etc/systemd/system -type l -name 'desktop-session.service' -delete 2>/dev/null || true
    rm -f /etc/systemd/system/desktop-session.service
    find /etc/systemd/system -type l -name 'plasma-mali@*.service' -delete 2>/dev/null || true
    if [[ "$AUTOSTART" == true ]]; then
        install -d -m 0755 /etc/systemd/system/graphical.target.wants \
            /etc/systemd/system/multi-user.target.wants
        ln -sfn /etc/systemd/system/plasma-mali@.service \
            "/etc/systemd/system/graphical.target.wants/plasma-mali@$USERNAME.service"
        ln -sfn /etc/systemd/system/plasma-mali@.service \
            "/etc/systemd/system/multi-user.target.wants/plasma-mali@$USERNAME.service"
    fi

    # Login shells and non-Plasma clients should not inherit the Adreno/KGSL
    # defaults that the generic builder writes when enable_mesa=true.
    if [[ -f /etc/environment ]]; then
        sed -i \
            -e '/^MESA_LOADER_DRIVER_OVERRIDE=kgsl$/d' \
            -e '/^GALLIUM_DRIVER=kgsl$/d' \
            -e '/^FD_FORCE_KGSL=1$/d' \
            /etc/environment
        ensure_env() {
            grep -q "^$1=" /etc/environment || printf '%s=%s\n' "$1" "$2" >> /etc/environment
        }
        ensure_env WAYLAND_DISPLAY wayland-0
        ensure_env QT_QPA_PLATFORM wayland
        ensure_env ANLAND 1
        ensure_env ANLAND_SOCKET /run/display.sock
        ensure_env ANLAND_DRM_DEVICE /dev/dri/renderD128
        ensure_env ANLAND_SKIP_IMPLICIT_SYNC_WAIT 1
        ensure_env XWAYLAND_GBM_DEVICE /dev/dri/renderD128
    fi
}

configure_kde_performance() {
    local home group effect
    home="$(getent passwd "$USERNAME" | cut -d: -f6)"
    group="$(id -gn "$USERNAME")"
    [[ -n "$home" && -d "$home" ]] || return 0
    if ! command -v kwriteconfig6 >/dev/null 2>&1 || \
       ! command -v runuser >/dev/null 2>&1; then
        log "kwriteconfig6/runuser unavailable; skipping KDE performance profile"
        return 0
    fi
    install -d -m 0700 -o "$USERNAME" -g "$group" "$home/.config"
    log "writing the low-overhead KDE compositor profile"
    runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        kwriteconfig6 --file kwinrc --group Compositing --key Enabled true
    runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        kwriteconfig6 --file kwinrc --group Compositing --key MaxFPS 60
    runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        kwriteconfig6 --file kwinrc --group Compositing --key LatencyPolicy Low
    for effect in blurEnabled contrastEnabled kwin4_effect_translucencyEnabled \
                  slideEnabled scaleEnabled fadeEnabled wobblywindowsEnabled \
                  magiclampEnabled diminactiveEnabled; do
        runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
            kwriteconfig6 --file kwinrc --group Plugins --key "$effect" false
    done
    runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        kwriteconfig6 --file plasmarc --group KDE --key AnimationDurationFactor 0
    runuser -u "$USERNAME" -- env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
        kwriteconfig6 --file kdeglobals --group KDE --key AnimationDurationFactor 0
}

cleanup_mesa_work() {
    if [[ -n "$MESA_WORK" ]]; then
        rm -rf "$MESA_WORK"
        MESA_WORK=""
    fi
}

cleanup() {
    log "cleaning build tree"
    rm -rf "$HY_ROOT/dhy" "$HY_ROOT/android-headers" "$HY_ROOT"/*.log "$HY_ROOT/compat.h"
    find "$HY_ROOT/inst" -name '*.la' -delete 2>/dev/null || true
    rm -rf "$HY_ROOT/inst/include" "$HY_ROOT/inst/lib/pkgconfig" "$HY_ROOT/inst/share"
    {
        printf 'user=%s\n' "$USERNAME"
        printf 'libhybris=%s\n' "$LIBHYBRIS_COMMIT"
        printf 'android_headers=%s\n' "$ANDROID_HEADERS_COMMIT"
        if [[ "$MESA_PATCHED" == true ]]; then
            printf 'mesa_source=%s\n' "$MESA_SOURCE_COMMIT"
            printf 'mesa_patch=mesa-zink-dummy-descriptors.patch\n'
        fi
        printf 'autostart=%s\n' "$AUTOSTART"
        printf 'built=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    } > "$HY_ROOT/etc/mali-build-info"
    chmod 0644 "$HY_ROOT/etc/mali-build-info"
}

trap cleanup_mesa_work EXIT

install_build_deps
fetch_sources
patch_sources
build_libhybris
install_mesa_build_deps
build_patched_mesa
install_runtime
configure_kde_performance
cleanup
log "Mali KDE stack installed for $USERNAME"
if [[ "$AUTOSTART" == true ]]; then
    log "service enabled: plasma-mali@$USERNAME.service"
else
    log "service installed but not enabled (desktop autostart is off)"
fi
