#!/system/bin/sh

# PVE LXC-compatible replacement for /vendor/bin/gpu_config.sh.
# Detects the DRM kernel driver via debugfs first, then sysfs (PVE LXC, including
# sys:mixed on unprivileged CTs, typically does not mount /sys/kernel/debug).
DEFAULT_GRALLOC="@GRALLOC@"
[ "$DEFAULT_GRALLOC" != "@GRALLOC@" ] || DEFAULT_GRALLOC=cros

detect_drm_driver() {
    node="$1"
    dev="$(basename "$node")"
    idx="${node#/dev/dri/renderD}"
    root="${PVE_SYSFS_ROOT:-}"
    if [ -r "${root}/sys/kernel/debug/dri/${idx}/name" ]; then
        cut -d' ' -f1 "${root}/sys/kernel/debug/dri/${idx}/name"
        return 0
    fi
    if [ -r "${root}/sys/class/drm/${dev}/device/uevent" ]; then
        drv="$(sed -n 's/^DRIVER=//p' "${root}/sys/class/drm/${dev}/device/uevent" | head -n 1)"
        if [ -n "$drv" ]; then
            echo "$drv"
            return 0
        fi
    fi
    if [ -L "${root}/sys/class/drm/${dev}/device/driver" ]; then
        basename "$(readlink "${root}/sys/class/drm/${dev}/device/driver")"
        return 0
    fi
    return 1
}

setup_vulkan() {
    echo "setup vulkan for driver: $1"
    case "$1" in
        i915|xe)
            setprop ro.hardware.vulkan intel
            ;;
        amdgpu)
            setprop ro.hardware.vulkan radeon
            ;;
        virtio_gpu)
            setprop ro.hardware.vulkan virtio
            ;;
        v3d|vc4)
            setprop ro.hardware.vulkan broadcom
            ;;
        msm_drm)
            setprop ro.hardware.vulkan freedreno
            ;;
        panfrost)
            setprop ro.hardware.vulkan panfrost
            ;;
        *)
            echo "not supported driver: $1"
            ;;
    esac
}

setup_render_node() {
    node=$(getprop ro.boot.redroid_gpu_node)
    if [ -n "$node" ]; then
        echo "force render node: $node"
        setprop gralloc.gbm.device "$node"
        chmod 666 "$node" 2>/dev/null || true
        if driver=$(detect_drm_driver "$node"); then
            setup_vulkan "$driver"
        else
            echo "WARNING: unable to detect DRM driver for $node"
        fi
        return 0
    fi

    if [ -d /sys/kernel/debug/dri ]; then
        for entry in /sys/kernel/debug/dri/*; do
            d="$(basename "$entry")"
            case "$d" in
                ''|*[!0-9]*) continue ;;
            esac
            if [ "$d" -ge 128 ] && [ -r "$entry/name" ]; then
                driver="$(cut -d' ' -f1 "$entry/name")"
                echo "DRI node exists, driver: $driver"
                setup_vulkan "$driver"
                case "$driver" in
                    i915|xe|amdgpu|nouveau|virtio_gpu|v3d|vc4|msm_drm|panfrost)
                        node="/dev/dri/renderD${d}"
                        echo "use render node: $node"
                        setprop gralloc.gbm.device "$node"
                        chmod 666 "$node" 2>/dev/null || true
                        return 0
                        ;;
                esac
            fi
        done
    fi

    for sysnode in /sys/class/drm/renderD*; do
        [ -d "$sysnode" ] || continue
        node="/dev/dri/$(basename "$sysnode")"
        [ -c "$node" ] || continue
        driver="$(detect_drm_driver "$node" || true)"
        [ -n "$driver" ] || continue
        echo "DRI node exists (sysfs), driver: $driver"
        setup_vulkan "$driver"
        case "$driver" in
            i915|xe|amdgpu|nouveau|virtio_gpu|v3d|vc4|msm_drm|panfrost)
                echo "use render node: $node"
                setprop gralloc.gbm.device "$node"
                chmod 666 "$node" 2>/dev/null || true
                return 0
                ;;
        esac
    done

    echo "NO qualified render node found"
    return 1
}

gpu_setup_host() {
    echo "use GPU host mode"
    setprop ro.hardware.egl mesa
    setprop ro.hardware.gralloc "$DEFAULT_GRALLOC"
    if [ -z "$(getprop ro.boot.redroid_fps)" ]; then
        setprop ro.boot.redroid_fps 30
    fi
}

gpu_setup_guest() {
    echo "use GPU guest mode"
    VENDOR_EGL_DIR=/vendor/lib64/egl
    SYSTEM_EGL_DIR=/system/lib64
    EGL_ANGLE=libEGL_angle.so
    EGL_SS=libEGL_swiftshader.so
    egl=

    if [ -f "$VENDOR_EGL_DIR/$EGL_ANGLE" ] || [ -f "$SYSTEM_EGL_DIR/$EGL_ANGLE" ]; then
        egl=angle
    elif [ -f "$VENDOR_EGL_DIR/$EGL_SS" ] || [ -f "$SYSTEM_EGL_DIR/$EGL_SS" ]; then
        egl=swiftshader
    else
        echo "ERROR no SW egl found!!!"
    fi

    setprop ro.hardware.egl "$egl"
    setprop ro.hardware.gralloc redroid
    setprop ro.hardware.vulkan pastel
}

gpu_setup() {
    mode=$(getprop ro.boot.redroid_gpu_mode guest)
    if [ "$mode" = "host" ]; then
        setup_render_node
        gpu_setup_host
    elif [ "$mode" = "guest" ]; then
        gpu_setup_guest
    elif [ "$mode" = "auto" ]; then
        echo "use GPU auto mode"
        if setup_render_node; then
            gpu_setup_host
        else
            gpu_setup_guest
        fi
    else
        echo "unknown mode: $mode"
    fi
}

if [ "${PVE_GPU_CONFIG_SOURCE_ONLY:-0}" != 1 ]; then
    gpu_setup
fi
