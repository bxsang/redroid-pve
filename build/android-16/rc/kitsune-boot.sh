#!/system/bin/sh
# KitsuneMagisk Next boot bootstrap for SELinux-disabled ReDroid PVE LXC.
# Modeled on AmanCode22/waydroidsu and Jordan231111/KitsuneMagisk scripts/live_setup.sh.
MD=/system/etc/init/magisk
ADB=/data/adb/magisk
MGR_PKG=io.github.jordan231111.magisk
stage="$1"

[ -x "$MD/magisk" ] || exit 0

ks_log() { log -t redroid-pve-kitsune -- "$1" 2>/dev/null || echo "redroid-pve-kitsune: $1"; }

if [ -x /sbin/magisk ]; then
  MT=/sbin
elif [ -x /debug_ramdisk/magisk ]; then
  MT=/debug_ramdisk
elif [ -d /sbin ] && [ ! -L /sbin ]; then
  MT=/sbin
else
  MT=/debug_ramdisk
  [ -d "$MT" ] || mkdir -p "$MT" 2>/dev/null
fi
[ -L "$MT" ] && { ks_log "$MT is a symlink"; exit 1; }

stage_bin() {
  mkdir -p "$ADB" /data/adb/modules /data/adb/post-fs-data.d /data/adb/service.d 2>/dev/null
  chmod 0700 /data/adb 2>/dev/null || true
  for f in magisk magisk32 magiskpolicy magiskinit magiskboot busybox init-ld bootctl \
           stub.apk util_functions.sh module_installer.sh boot_patch.sh \
           uninstaller.sh addon.d.sh app_functions.sh; do
    [ -f "$MD/$f" ] || continue
    cmp -s "$MD/$f" "$ADB/$f" || { cp -af "$MD/$f" "$ADB/$f" && chmod 0755 "$ADB/$f"; }
  done
}

do_prepare() {
  [ -x "$MT/magisk" ] && [ -f "$MT/.redroid-pve-live" ] && return 0
  if ! grep -q " $MT " /proc/mounts 2>/dev/null; then
    mount -t tmpfs -o 'mode=0755' magisk "$MT" 2>/dev/null || return 1
  fi
  if [ ! -x "$MT/magisk" ]; then
    for f in magisk magiskpolicy busybox; do
      [ -f "$MD/$f" ] || return 1
      cp -af "$MD/$f" "$MT/$f" || return 1
      chmod 0755 "$MT/$f"
    done
    for f in magisk32 stub.apk; do
      [ -f "$MD/$f" ] || continue
      cp -af "$MD/$f" "$MT/$f" && chmod 0755 "$MT/$f"
    done
    ln -sf ./magisk "$MT/su"
    ln -sf ./magisk "$MT/resetprop"
    ln -sf ./magiskpolicy "$MT/supolicy"
  fi
  mkdir -p "$MT/.magisk/device" "$MT/.magisk/worker" || return 1
  chmod 0711 "$MT/.magisk" "$MT/.magisk/device" 2>/dev/null
  if ! grep -q " $MT/.magisk/worker " /proc/mounts 2>/dev/null; then
    mount -t tmpfs -o 'mode=0755' magisk "$MT/.magisk/worker" 2>/dev/null
    mount --make-private "$MT/.magisk/worker" 2>/dev/null
  fi
  : > "$MT/.magisk/config" 2>/dev/null
  : > "$MT/.redroid-pve-live"
  chmod 0711 "$MT" 2>/dev/null
  export MAGISKTMP="$MT"
  MAKEDEV=1 "$MT/magisk" --preinit-device >/dev/null 2>&1 || true
  return 0
}

do_policy() {
  [ -d /sys/fs/selinux ] || return 0
  MP="$ADB/magiskpolicy"
  [ -x "$MP" ] || MP="$MD/magiskpolicy"
  "$MP" --live --magisk >/dev/null 2>&1 || true
  return 0
}

case "$stage" in
  prepare)
    stage_bin
    do_prepare || { ks_log "runtime prepare failed for $MT"; exit 1; }
    do_policy
    ;;
  post-fs-data|service|zygote-restart)
    stage_bin
    do_prepare || { ks_log "runtime prepare failed for $MT"; exit 1; }
    do_policy
    export MAGISKTMP="$MT"
    [ -x "$MT/magisk" ] || exit 1
    if command -v timeout >/dev/null 2>&1; then
      timeout 120 "$MT/magisk" --"$stage"
    else
      "$MT/magisk" --"$stage"
    fi
    ;;
  boot-complete)
    stage_bin
    do_prepare || { ks_log "runtime prepare failed for $MT"; exit 1; }
    do_policy
    export MAGISKTMP="$MT"
    if command -v timeout >/dev/null 2>&1; then
      timeout 120 "$MT/magisk" --boot-complete
    else
      "$MT/magisk" --boot-complete
    fi
    if [ -f "$MD/kitsune.apk" ] && ! pm path --user 0 "$MGR_PKG" >/dev/null 2>&1; then
      ks_log "Installing KitsuneMagisk Next manager APK"
      pm install -r "$MD/kitsune.apk" >/dev/null 2>&1 || ks_log "Manager APK install failed (retry after unlock)"
    fi
    ;;
  *)
    exit 0
    ;;
esac
