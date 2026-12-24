#!/system/bin/sh
# redroid-pve: processes spawned from adb shell (e.g. scrcpy-server) inherit
# neither zygote's LD_PRELOAD nor an exported preload that adbd strips, so their
# ashmem-memfd compat shim is missing and Codec2 fails with NO_MEMORY.
# Preload the 64-bit ashmem shim here; zygote keeps exec'ing app_process64
# directly and is unaffected.
case ":${LD_PRELOAD:-}:" in
    *:/system/lib64/libholtdroid_ashmem.so:*) ;;
    *) export LD_PRELOAD="/system/lib64/libholtdroid_ashmem.so${LD_PRELOAD:+:$LD_PRELOAD}" ;;
esac
exec /system/bin/app_process64 "$@"
