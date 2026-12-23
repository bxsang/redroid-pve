#!/system/bin/sh

# Enable Codec2 (includes software Opus encoder c2.android.opus.encoder in swcodec APEX)
# and pick a pool mask compatible with the active gralloc backend.
setprop debug.stagefright.c2inputsurface -1
setprop debug.stagefright.ccodec 4
if [ "$(getprop ro.boot.redroid_gpu_mode guest)" = guest ] && [ -e /dev/dma_heap/system ]; then
    setprop debug.stagefright.c2-poolmask 327680
else
    setprop debug.stagefright.c2-poolmask 851968
fi
