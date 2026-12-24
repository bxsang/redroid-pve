#!/bin/sh
# Rewrites Android 16 init rc files for mainline/PVE kernels:
# - Replaces bpfloader with holtdroid_netbpfload (uname shim)
# - Grants CAP_BPF to netd
# - Adds libholtdroid_ashmem.so LD_PRELOAD to vendor services and 32-bit system services
#   (global early-init LD_PRELOAD in pve-ashmem.rc serves 64-bit system/APEX processes)
# Adapted from holtdroid/holtdroid-redroid build/kernel-compat/patch-rc.sh (Apache-2.0).
set -eu
ROOT="${1:-/in}"
cd "$ROOT"

python3 /tools/patch_props.py init-rc --input system/etc/init/hw/init.rc --output system/etc/init/hw/init.rc
python3 /tools/patch_props.py common-rc --input vendor/etc/init/redroid.common.rc --output vendor/etc/init/redroid.common.rc
python3 /tools/patch_props.py netd-rc --input system/etc/init/netd.rc --output system/etc/init/netd.rc

if [ -f system/etc/cgroups.json ]; then
  python3 /tools/patch_props.py cgroups-json --input system/etc/cgroups.json --output system/etc/cgroups.json
fi
if [ -f system/etc/init/keystore2.rc ]; then
  python3 /tools/patch_props.py keystore2-rc --input system/etc/init/keystore2.rc --output system/etc/init/keystore2.rc
fi

if [ -f system/etc/init/incidentd.rc ]; then
  python3 /tools/patch_props.py disable-service --input system/etc/init/incidentd.rc --output system/etc/init/incidentd.rc --service incidentd
fi
if [ -f vendor/etc/init/rild.rc ]; then
  python3 /tools/patch_props.py disable-service --input vendor/etc/init/rild.rc --output vendor/etc/init/rild.rc --service vendor.ril-daemon
fi

elf32() {
  case "$1" in
  /apex/*)
    case "$1" in *32) return 0 ;; esac
    return 1
    ;;
  /system/*)
    target="$ROOT/${1#/}"
    [ -f "$target" ] && [ "$(od -An -tx1 -j4 -N1 "$target" | tr -d ' ')" = 01 ]
    ;;
  *) return 1 ;;
  esac
}

for f in $(find system/etc/init system/system_ext/etc/init vendor/etc/init -name '*.rc' 2>/dev/null | sort); do
  case "$f" in
    vendor/*) part=vendor ;;
    *) part=system ;;
  esac
  : > /tmp/rc
  add=""
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
    "service "*)
      # shellcheck disable=SC2086
      set -- $line
      add=""
      if [ "$part" = vendor ]; then
        add=libholtdroid_ashmem.so
      elif [ "$#" -ge 3 ] && elf32 "$3"; then
        add=/system/lib/libholtdroid_ashmem.so
      fi
      ;;
    esac
    printf '%s\n' "$line" >> /tmp/rc
    case "$line" in
      *\\) ;;
      *)
        if [ -n "$add" ]; then
          printf '    setenv LD_PRELOAD %s\n' "$add" >> /tmp/rc
          add=""
        fi
        ;;
    esac
  done < "$f"
  cmp -s "$f" /tmp/rc || cp /tmp/rc "$f"
done

for f in $(grep -rlE '^ *exec(_background)? .*-- /(vendor|odm)/' system/etc/init system/system_ext/etc/init vendor/etc/init 2>/dev/null || true); do
  sed -i -E 's#^( *exec(_background)? .*-- )(/(vendor|odm)/)#\1/system/bin/env LD_PRELOAD=libholtdroid_ashmem.so \3#' "$f"
done

# Guard assertions
! grep -rqE '^ *exec(_background)? .*-- /(vendor|odm)/' system/etc/init system/system_ext/etc/init vendor/etc/init 2>/dev/null
if [ -f system/etc/init/hw/init.zygote64_32.rc ]; then
  grep -A1 '^service zygote_secondary ' system/etc/init/hw/init.zygote64_32.rc | grep -q 'setenv LD_PRELOAD /system/lib/libholtdroid_ashmem.so'
fi
grep -rq 'setenv LD_PRELOAD libholtdroid_ashmem.so' vendor/etc/init
! grep -rh -B1 '^    setenv LD_PRELOAD' system/etc/init system/system_ext/etc/init vendor/etc/init 2>/dev/null | grep -q '\\$'

# Preload libholtdroid_selinux.so into servicemanager after global ashmem LD_PRELOAD.
python3 /tools/patch_props.py servicemanager-rc \
  --input system/etc/init/servicemanager.rc \
  --output system/etc/init/servicemanager.rc \
  --global-ld-preload /system/lib64/libholtdroid_ashmem.so

chmod 644 system/etc/init/hw/init.rc vendor/etc/init/redroid.common.rc system/etc/init/netd.rc system/etc/init/servicemanager.rc
[ ! -f system/etc/init/keystore2.rc ] || chmod 644 system/etc/init/keystore2.rc
[ ! -f system/etc/cgroups.json ] || chmod 644 system/etc/cgroups.json
rm -f /tmp/rc
