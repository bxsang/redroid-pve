# syntax=docker/dockerfile:1.7
# Multi-stage Path B repack/overlay builder for Android 16 (redroid/redroid:16.0.0-latest) -> PVE LXC.
# Requires build contexts:
#   default context : build/android-16
#   --build-context payloads=<staged payloads dir with houdini/, gapps/, kitsune/>
#
# Does NOT run any binary inside the Android image stage (APEX is unmounted during docker build).

ARG BASE_IMAGE=docker.io/redroid/redroid@sha256:d89f520484bd16aac244e9832a150f72a8b9296f0b4439f3667c8181d1f3b77f
ARG DEBIAN_IMAGE=docker.io/library/debian:trixie-slim@sha256:a29215f6a35e51e22adffa17f89e9d2ef06214e64a2bad10d765c46aea49f11f
ARG VULKAN=mesa
ARG ARM_TRANSLATOR=houdini
ARG GAPPS=sdk
ARG LAUNCHER=lawnchair
ARG BROWSER=chrome
ARG ROOT_IMPL=kitsune
ARG CODEC2=on
ARG GRALLOC=cros

FROM ${BASE_IMAGE} AS base

FROM --platform=linux/amd64 ${DEBIAN_IMAGE} AS ndk-tools
ARG NDK=r28c
ARG NDK_SHA1=a7b54a5de87fecd125a17d54f73c446199e72a64
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl unzip && rm -rf /var/lib/apt/lists/*
WORKDIR /w
RUN set -eux; \
    curl -fsSLo ndk.zip "https://dl.google.com/android/repository/android-ndk-${NDK}-linux.zip"; \
    echo "${NDK_SHA1}  ndk.zip" | sha1sum -c -; \
    unzip -q ndk.zip; \
    mv "android-ndk-${NDK}" ndk; \
    rm ndk.zip

FROM ndk-tools AS shims-build
COPY shims/ashmem.c shims/uname.c shims/selinux.c shims/houdini_a16_shim.c /w/src/
RUN set -eux; \
    TC=/w/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin; \
    CC64_30="$TC/x86_64-linux-android30-clang"; \
    CC32_30="$TC/i686-linux-android30-clang"; \
    CC64_35="$TC/x86_64-linux-android35-clang"; \
    CC32_35="$TC/i686-linux-android35-clang"; \
    mkdir -p /out/system/lib64 /out/system/lib /out/vendor/lib64 /out/vendor/lib; \
    "$CC64_30" -shared -fPIC -O2 -Wall -Werror -o /out/system/lib64/libholtdroid_uname.so /w/src/uname.c; \
    "$CC64_30" -shared -fPIC -O2 -Wall -Werror -o /out/system/lib64/libholtdroid_ashmem.so /w/src/ashmem.c; \
    "$CC32_30" -shared -fPIC -O2 -Wall -Werror -o /out/system/lib/libholtdroid_ashmem.so /w/src/ashmem.c; \
    "$CC64_30" -shared -fPIC -O2 -Wall -Werror -o /out/system/lib64/libholtdroid_selinux.so /w/src/selinux.c; \
    cp /out/system/lib64/libholtdroid_ashmem.so /out/vendor/lib64/; \
    cp /out/system/lib/libholtdroid_ashmem.so /out/vendor/lib/; \
    "$CC64_35" -shared -fPIC -O2 -Wall -Wextra -fvisibility=hidden -Wl,-soname,libhoudini_a16_shim.so \
        -o /out/system/lib64/libhoudini_a16_shim.so /w/src/houdini_a16_shim.c -ldl -llog; \
    "$CC32_35" -shared -fPIC -O2 -Wall -Wextra -fvisibility=hidden -Wl,-soname,libhoudini_a16_shim.so \
        -o /out/system/lib/libhoudini_a16_shim.so /w/src/houdini_a16_shim.c -ldl -llog; \
    "$TC/llvm-nm" -D /out/system/lib64/libhoudini_a16_shim.so | grep -q ' NativeBridgeItf$'; \
    "$TC/llvm-nm" -D /out/system/lib/libhoudini_a16_shim.so | grep -q ' NativeBridgeItf$'; \
    "$TC/llvm-strip" /out/system/lib64/*.so /out/system/lib/*.so /out/vendor/lib64/*.so /out/vendor/lib/*.so; \
    chmod 644 /out/system/lib64/*.so /out/system/lib/*.so /out/vendor/lib64/*.so /out/vendor/lib/*.so

FROM --platform=linux/amd64 ${DEBIAN_IMAGE} AS mesa-build
ARG MESA_VERSION=26.2.5
ARG MESA_SHA256=794b3d1729075dae7ebd47c7283b7ca0cdb5dec668f7f11cc0a5d82f6138a0a5
ARG API=30
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils python3 python3-mako python3-yaml python3-packaging python3-ply \
      gcc g++ meson ninja-build pkgconf glslang-tools bison flex \
      llvm-19-dev libclang-19-dev clang-19 libllvmspirvlib-19-dev spirv-tools libdrm-dev zlib1g-dev libexpat1-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /w
COPY --from=ndk-tools /w/ndk /w/ndk
RUN set -eux; \
    curl -fsSLo mesa.tar.xz "https://archive.mesa3d.org/mesa-${MESA_VERSION}.tar.xz"; \
    echo "${MESA_SHA256}  mesa.tar.xz" | sha256sum -c -; \
    mkdir mesa; \
    tar -xJf mesa.tar.xz -C mesa --strip-components=1; \
    rm mesa.tar.xz
RUN set -eux; \
    meson setup native mesa --prefix=/opt/mesa-native -Dbuildtype=release \
      -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers=intel -Dopengl=false -Degl=disabled -Dgbm=disabled -Dglx=disabled \
      -Dgles1=disabled -Dgles2=disabled -Dllvm=enabled -Dshared-llvm=enabled \
      -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
      -Dvalgrind=disabled -Dlibunwind=disabled -Dzstd=disabled; \
    ninja -C native; \
    meson install -C native; \
    rm -rf native
COPY shims/android-x86_64.ini /w/
RUN set -eux; \
    export PATH=/opt/mesa-native/bin:$PATH; \
    sed -i "s/@API@/${API}/g" android-x86_64.ini; \
    meson setup cross mesa --cross-file android-x86_64.ini -Dbuildtype=release -Dstrip=true -Ddefault_library=static \
      -Dplatforms=android -Dplatform-sdk-version=${API} -Dandroid-stub=true -Dandroid-libbacktrace=disabled -Dandroid-strict=false \
      -Dgallium-drivers= -Dvulkan-drivers=amd,intel -Dopengl=false -Degl=disabled -Dgbm=disabled -Dglx=disabled -Dgles1=disabled -Dgles2=disabled \
      -Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system -Dallow-fallback-for=libdrm \
      -Dvalgrind=disabled -Dlibunwind=disabled -Dzstd=disabled -Dvideo-codecs=; \
    ninja -C cross src/amd/vulkan/libvulkan_radeon.so src/intel/vulkan/libvulkan_intel.so; \
    mkdir /out; \
    cp cross/src/amd/vulkan/libvulkan_radeon.so /out/vulkan.radeon.so; \
    cp cross/src/intel/vulkan/libvulkan_intel.so /out/vulkan.intel.so; \
    for f in /out/*.so; do \
      if /w/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-readelf -d "$f" | grep NEEDED | grep -v -E '\[lib(c|m|dl|z|log|sync|hardware|nativewindow)\.so\]'; then \
        exit 1; \
      fi; \
    done; \
    chmod 644 /out/*.so; \
    rm -rf mesa cross

FROM scratch AS vulkan-mesa
COPY --from=mesa-build /out/ /

FROM scratch AS vulkan-stock

FROM vulkan-${VULKAN} AS vulkan-selected

FROM --platform=linux/amd64 ${DEBIAN_IMAGE} AS patch-stage
ARG ARM_TRANSLATOR=houdini
ARG LAUNCHER=lawnchair
ARG BROWSER=chrome
ARG ROOT_IMPL=kitsune
ARG CODEC2=on
ARG GRALLOC=cros
RUN apt-get update && apt-get install -y --no-install-recommends python3 && rm -rf /var/lib/apt/lists/*
COPY tools/patch_props.py /tools/patch_props.py
COPY rc/ /rc/
COPY shims/holtdroid-iptables-restore /shims/holtdroid-iptables-restore
COPY --from=base /system/build.prop /work/system/build.prop
COPY --from=base /vendor/build.prop /work/vendor/build.prop
COPY --from=base /odm/etc/build.prop /work/odm/etc/build.prop
COPY --from=base /system/etc/cgroups.json /work/system/etc/cgroups.json
COPY --from=base /vendor/bin/gpu_config.sh /work/vendor/bin/gpu_config.sh
COPY --from=base /system/etc/mkshrc /work/system/etc/mkshrc
COPY --from=base /system/etc/init/ /work/system/etc/init/
COPY --from=base /system/system_ext/etc/init/ /work/system/system_ext/etc/init/
COPY --from=base /vendor/etc/init/ /work/vendor/etc/init/
COPY --from=base /system/bin/ /work/system/bin/
RUN set -eux; \
    cd /work; \
    cp /rc/pve-ashmem.rc system/etc/init/pve-ashmem.rc; \
    cp /rc/pve-netbpfload.rc system/etc/init/pve-netbpfload.rc; \
    if [ "${CODEC2}" = on ]; then cp /rc/pve-c2.rc vendor/etc/init/redroid.c2.rc; fi; \
    if [ "${ROOT_IMPL}" = kitsune ]; then \
      python3 /tools/patch_props.py bootanim-rc --input system/etc/init/bootanim.rc --output system/etc/init/bootanim.rc; \
    fi; \
    LAUNCHER_PKG="$( [ "${LAUNCHER}" = lawnchair ] && echo app.lawnchair || true )"; \
    LAUNCHER_CMP="$( [ "${LAUNCHER}" = lawnchair ] && echo app.lawnchair/app.lawnchair.LawnchairLauncher || true )"; \
    BROWSER_PKG="$( [ "${BROWSER}" = chrome ] && echo com.android.chrome || true )"; \
    if [ -n "${LAUNCHER_PKG}${BROWSER_PKG}" ]; then \
      cp /rc/pve-defaults.rc system/etc/init/pve-defaults.rc; \
    fi; \
    python3 /tools/patch_props.py vendor-props \
      --vendor vendor/build.prop --system system/build.prop --odm odm/etc/build.prop \
      --out-vendor vendor/build.prop --out-odm odm/etc/build.prop \
      --arm-translator "${ARM_TRANSLATOR}" --codec2 "${CODEC2}"; \
    BRIDGE_VAL="$( [ "${ARM_TRANSLATOR}" = houdini ] && echo libhoudini_a16_shim.so || echo 0 )"; \
    python3 /tools/patch_props.py set-props \
      --input system/build.prop --output system/build.prop \
      "ro.dalvik.vm.native.bridge=${BRIDGE_VAL}" \
      "persist.sys.fuse.bpf.override=false"; \
    sh /rc/patch-rc.sh /work; \
    grep -q 'symlink /dev/pts/ptmx /dev/ptmx' system/etc/init/hw/init.rc; \
    ! grep -q 'mount sysfs sysfs /sys remount rw nodev' system/etc/init/hw/init.rc; \
    grep -q 'mount none /data /data bind' vendor/etc/init/redroid.common.rc; \
    grep -q 'chmod 0666 /dev/dma_heap/system' vendor/etc/init/redroid.common.rc; \
    ! grep -q 'chown system system /dev/dma_heap/system' vendor/etc/init/redroid.common.rc; \
    grep -q '"MaxActivationDepth": 0' system/etc/cgroups.json; \
    grep -q '    rlimit memlock 8388608 8388608' system/etc/init/keystore2.rc; \
    sed "s/@GRALLOC@/${GRALLOC}/g" /rc/pve-gpu-config.sh > vendor/bin/gpu_config.sh; \
    grep -q "^DEFAULT_GRALLOC=\"${GRALLOC}\"\$" vendor/bin/gpu_config.sh; \
    if ! grep -q 'stty -tostop' system/etc/mkshrc; then \
      printf '\nstty -tostop 2>/dev/null || true\n' >> system/etc/mkshrc; \
    fi; \
    mkdir -p /out/system/etc/init /out/system/system_ext/etc/init /out/vendor/etc/init \
             /out/system/bin/holtdroid-xtables /out/vendor/bin /out/odm/etc /out/root /out/sbin \
             /out/data /out/apex /out/ipc /out/dev /out/sys /out/proc /out/mnt /out/data_mirror \
             /out/metadata /out/cache /out/storage /out/debug_ramdisk; \
    cp -a system/etc/init/. /out/system/etc/init/; \
    cp -a system/system_ext/etc/init/. /out/system/system_ext/etc/init/; \
    cp -a vendor/etc/init/. /out/vendor/etc/init/; \
    cp system/build.prop /out/system/build.prop; \
    cp system/etc/cgroups.json /out/system/etc/cgroups.json; \
    cp vendor/build.prop /out/vendor/build.prop; \
    cp odm/etc/build.prop /out/odm/etc/build.prop; \
    cp vendor/bin/gpu_config.sh /out/vendor/bin/gpu_config.sh; \
    cp /rc/pve-post-fs-data.sh /out/vendor/bin/post-fs-data.redroid.sh; \
    cp /rc/redroid.c2.sh /out/vendor/bin/redroid.c2.sh; \
    cp /rc/pve-netbpfload.sh /out/system/bin/holtdroid-netbpfload.sh; \
    if [ -n "${LAUNCHER_PKG}${BROWSER_PKG}" ]; then \
      sed \
        -e "s|@DEFAULT_LAUNCHER_PKG@|${LAUNCHER_PKG}|g" \
        -e "s|@DEFAULT_LAUNCHER_COMPONENT@|${LAUNCHER_CMP}|g" \
        -e "s|@DEFAULT_BROWSER_PKG@|${BROWSER_PKG}|g" \
        /rc/pve-apply-defaults.sh > /out/system/bin/pve-apply-defaults.sh; \
      ! grep -q '@DEFAULT_' /out/system/bin/pve-apply-defaults.sh; \
      chmod 755 /out/system/bin/pve-apply-defaults.sh; \
    fi; \
    [ "$(readlink system/bin/app_process)" = app_process64 ]; \
    cp /rc/app_process.sh /out/system/bin/app_process; \
    grep -q 'exec /system/bin/app_process64' /out/system/bin/app_process; \
    [ "$(readlink system/bin/iptables-restore)" = iptables ]; \
    [ "$(readlink system/bin/ip6tables-restore)" = iptables ]; \
    ln -s holtdroid-iptables-restore /out/system/bin/iptables-restore; \
    ln -s holtdroid-iptables-restore /out/system/bin/ip6tables-restore; \
    ln -s /system/bin/iptables /out/system/bin/holtdroid-xtables/iptables-restore; \
    ln -s /system/bin/iptables /out/system/bin/holtdroid-xtables/ip6tables-restore; \
    cp /shims/holtdroid-iptables-restore /out/system/bin/holtdroid-iptables-restore; \
    cp system/etc/mkshrc /out/system/etc/mkshrc; \
    cp system/etc/mkshrc /out/system/etc/profile; \
    cp system/etc/mkshrc /out/system/etc/suid_profile; \
    cp system/etc/mkshrc /out/root/.mkshrc; \
    cp system/etc/mkshrc /out/root/.profile; \
    ln -s /init /out/sbin/init; \
    printf '%s\n' \
      '#!/system/bin/sh' \
      'DEFAULT_BOOTARGS="androidboot.hardware=redroid ro.boot.redroid_fps=60 androidboot.redroid_dpi=320"' \
      'if [ $# -gt 0 ]; then' \
      '    exec /init "$@"' \
      'else' \
      '    exec /init $DEFAULT_BOOTARGS' \
      'fi' > /out/sbin/entrypoint.sh; \
    chmod 644 /out/system/build.prop /out/system/etc/cgroups.json /out/system/etc/mkshrc /out/system/etc/profile /out/system/etc/suid_profile /out/root/.mkshrc /out/root/.profile; \
    chmod 600 /out/vendor/build.prop /out/odm/etc/build.prop; \
    chmod 755 /out/vendor/bin/gpu_config.sh /out/vendor/bin/post-fs-data.redroid.sh /out/vendor/bin/redroid.c2.sh \
              /out/system/bin/holtdroid-netbpfload.sh /out/system/bin/holtdroid-iptables-restore \
              /out/system/bin/app_process /out/system/bin/holtdroid-xtables /out/sbin/entrypoint.sh; \
    find /out/system/etc/init /out/system/system_ext/etc/init /out/vendor/etc/init -type d -exec chmod 755 {} +; \
    find /out/system/etc/init /out/system/system_ext/etc/init /out/vendor/etc/init -type f -exec chmod 644 {} +

FROM --platform=linux/amd64 ${DEBIAN_IMAGE} AS payloads-norm
COPY --from=payloads / /in/
RUN set -eux; \
    mkdir -p /out/system /out/vendor; \
    if [ -d /in/houdini/system ]; then \
      cp -a /in/houdini/system/. /out/system/; \
      find /out/system/lib64 /out/system/lib /out/system/etc/binfmt_misc -type f -exec chmod 644 {} + 2>/dev/null || true; \
      find /out/system/bin -type f -exec chmod 755 {} + 2>/dev/null || true; \
    fi; \
    for pdir in gapps chrome launcher; do \
      if [ -d "/in/${pdir}/system" ]; then \
        cp -a "/in/${pdir}/system/." /out/system/; \
      fi; \
    done; \
    find /out/system/product /out/system/system_ext -type d -exec chmod 755 {} + 2>/dev/null || true; \
    find /out/system/product /out/system/system_ext -type f -exec chmod 644 {} + 2>/dev/null || true; \
    if [ -d /in/kitsune/system ]; then \
      cp -a /in/kitsune/system/. /out/system/; \
      chmod 755 /out/system/etc/init/magisk; \
      find /out/system/etc/init/magisk -type f -exec chmod 755 {} +; \
      chmod 644 /out/system/etc/init/magisk/*.apk /out/system/etc/init/magisk/*.sh 2>/dev/null || true; \
      chmod 755 /out/system/etc/init/magisk/kitsune-boot.sh 2>/dev/null || true; \
    fi; \
    find /out -type d -exec chmod 755 {} +

FROM base AS final
COPY --from=patch-stage --chown=0:0 /out/data /data
COPY --from=patch-stage --chown=0:0 /out/apex /apex
COPY --from=patch-stage --chown=0:0 /out/ipc /ipc
COPY --from=patch-stage --chown=0:0 /out/dev /dev
COPY --from=patch-stage --chown=0:0 /out/sys /sys
COPY --from=patch-stage --chown=0:0 /out/proc /proc
COPY --from=patch-stage --chown=0:0 /out/mnt /mnt
COPY --from=patch-stage --chown=0:0 /out/sbin /sbin
COPY --from=patch-stage --chown=0:0 /out/data_mirror /data_mirror
COPY --from=patch-stage --chown=0:0 /out/metadata /metadata
COPY --from=patch-stage --chown=0:0 /out/cache /cache
COPY --from=patch-stage --chown=0:0 /out/storage /storage
COPY --from=patch-stage --chown=0:0 /out/debug_ramdisk /debug_ramdisk
COPY --from=patch-stage --chown=0:0 /out/root /root
COPY --from=patch-stage --chown=0:0 /out/system/etc/init/ /system/etc/init/
COPY --from=patch-stage --chown=0:0 /out/system/system_ext/etc/init/ /system/system_ext/etc/init/
COPY --from=patch-stage --chown=0:0 /out/vendor/etc/init/ /vendor/etc/init/
COPY --from=patch-stage --chown=0:0 /out/system/build.prop /system/build.prop
COPY --from=patch-stage --chown=0:0 /out/system/etc/cgroups.json /system/etc/cgroups.json
COPY --from=patch-stage --chown=0:0 /out/vendor/build.prop /vendor/build.prop
COPY --from=patch-stage --chown=0:0 /out/odm/etc/build.prop /odm/etc/build.prop
COPY --from=patch-stage --chown=0:0 /out/system/etc/mkshrc /system/etc/mkshrc
COPY --from=patch-stage --chown=0:0 /out/system/etc/profile /system/etc/profile
COPY --from=patch-stage --chown=0:0 /out/system/etc/suid_profile /system/etc/suid_profile
COPY --from=patch-stage --chown=0:2000 /out/system/bin/ /system/bin/
COPY --from=patch-stage --chown=0:2000 /out/vendor/bin/ /vendor/bin/
COPY --from=shims-build --chown=0:0 /out/ /
COPY --from=vulkan-selected --chown=0:0 / /vendor/lib64/hw/
COPY --from=payloads-norm --chown=0:0 /out/system/ /system/
ENTRYPOINT ["/sbin/entrypoint.sh"]
