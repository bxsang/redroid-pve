#!/system/bin/sh

## 1. Enable memfd when /dev/ashmem is missing (Linux 5.18+ / PVE kernels)
[ -c /dev/ashmem ] || setprop sys.use_memfd 1

## 2. Unmount duplicate devpts overlays so /dev/ptmx pairs cleanly with /dev/pts (adb shell)
while [ "$(grep -c " /dev/pts " /proc/mounts 2>/dev/null || echo 0)" -gt 1 ]; do
    /system/bin/umount /dev/pts 2>/dev/null || break
done
chmod 0666 /dev/pts/ptmx 2>/dev/null || true

## 3. Unmount duplicate /proc overlays to restore LXCFS view (accurate memory/cgroup quotas)
while [ "$(grep -c " /proc " /proc/mounts 2>/dev/null || echo 0)" -gt 1 ]; do
    /system/bin/umount -l /proc 2>/dev/null || break
done

## 4. Fallback: generate APEX linkerconfig only if init's perform_apex_config did not populate it
if [ -x /apex/com.android.runtime/bin/linkerconfig ]; then
    LC_SIZE=$(wc -c < /linkerconfig/ld.config.txt 2>/dev/null | tr -d '[:space:]')
    if [ "${LC_SIZE:-0}" -le 16 ]; then
        /apex/com.android.runtime/bin/linkerconfig --target /linkerconfig 2>/dev/null || true
    fi
fi

## 5. Ensure /dev/tty exists for job control and interactive console tools
if [ ! -c /dev/tty ]; then
    /system/bin/mknod -m 666 /dev/tty c 5 0 2>/dev/null || true
fi

## 6. Start console service (/dev/console)
start console 2>/dev/null || true
