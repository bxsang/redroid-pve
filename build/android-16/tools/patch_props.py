#!/usr/bin/env python3
"""Idempotent property and init.rc patchers for Android 16 PVE LXC repacking."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

KITSUNE_RC_BEGIN = "# >>> redroid-pve KitsuneMagisk Next bootstrap >>>"
KITSUNE_RC_END = "# <<< redroid-pve KitsuneMagisk Next bootstrap <<<"

KITSUNE_RC_BLOCK = f"""{KITSUNE_RC_BEGIN}
on post-fs-data
    exec - root root -- /system/bin/sh /system/etc/init/magisk/kitsune-boot.sh prepare
    exec - root root -- /system/bin/sh /system/etc/init/magisk/kitsune-boot.sh post-fs-data

on property:sys.boot_completed=1
    exec - root root -- /system/bin/sh /system/etc/init/magisk/kitsune-boot.sh service
    exec - root root -- /system/bin/sh /system/etc/init/magisk/kitsune-boot.sh boot-complete

on property:init.svc.zygote=restarting
    exec - root root -- /system/bin/sh /system/etc/init/magisk/kitsune-boot.sh zygote-restart
{KITSUNE_RC_END}
"""

FALLBACK_BOOTANIM_RC = """service bootanim /system/bin/bootanimation
    class core animation
    user graphics
    group graphics audio
    disabled
    oneshot
    ioprio rt 0
    task_profiles MaxPerformance
"""

# LXC bind-mounts its own /dev/ptmx (old devpts) while Android 16 first-stage init
# mounts a second devpts on /dev/pts. On privileged CTs both mounts succeed, so
# logwrap PTY children (linkerconfig) open /dev/pts/N in the wrong instance and exit
# 255 after the 1 s poll. Repoint /dev/ptmx at the root of the mounted devpts before
# any early-init command runs.
PTMX_EARLY_INIT_BLOCK = """    # redroid-pve: pair /dev/ptmx with the devpts mounted at /dev/pts so that
    # init's logwrap PTY children work on privileged LXC (fixes linkerconfig exit 255).
    umount /dev/ptmx
    rm /dev/ptmx
    symlink /dev/pts/ptmx /dev/ptmx
    chmod 0666 /dev/pts/ptmx
"""

# KitsuneMagisk 31024's check_data() skips post-fs-data unless /data appears as a
# mountpoint in /proc/mounts. On LXC, /data is normally a directory on rootfs, so
# magiskd skips reading trusted_cert from /sbin/stub.apk and uninstalls the manager
# app on APK signature mismatch.
DATA_MOUNT_EARLY_INIT_BLOCK = """    # redroid-pve: make /data a mountpoint in /proc/mounts so KitsuneMagisk's
    # check_data() runs post-fs-data and trusts /sbin/stub.apk instead of uninstalling the app.
    mount none /data /data bind
"""


def update_props(text: str, updates: dict[str, str | None]) -> str:
    """Set or delete key=value properties idempotently while preserving comments and order."""
    seen: set[str] = set()
    out: list[str] = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped and not stripped.startswith("#") and "=" in line:
            key = line.split("=", 1)[0].strip()
            if key in updates:
                val = updates[key]
                if val is None:
                    seen.add(key)
                    continue
                if key not in seen:
                    out.append(f"{key}={val}")
                    seen.add(key)
                continue
        out.append(line)
    for key, val in updates.items():
        if val is not None and key not in seen:
            out.append(f"{key}={val}")
    return "\n".join(out) + "\n"


def get_prop(text: str, key: str) -> str | None:
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped and not stripped.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            if k.strip() == key:
                return v
    return None


def patch_vendor_props(
    vendor_text: str,
    system_text: str,
    *,
    arm_translator: str = "houdini",
    codec2: bool = True,
    lazy_camera: bool = False,
) -> str:
    updates: dict[str, str | None] = {
        "service.adb.root": "1",
        "ro.logd.kernel": "false",
        "ro.logd.auditd": "false",
        "persist.sys.fuse.bpf.override": "false",
        "pm.dexopt.disable_bg_dexopt": "true",
    }
    sdk_raw = get_prop(system_text, "ro.build.version.sdk")
    if not sdk_raw or not sdk_raw.isdigit():
        raise ValueError("Missing or invalid ro.build.version.sdk in system/build.prop")
    if int(sdk_raw) >= 31:
        updates["pm.dexopt.first-boot"] = "skip"

    if arm_translator == "houdini":
        updates.update(
            {
                "ro.dalvik.vm.native.bridge": "libhoudini_a16_shim.so",
                "ro.dalvik.vm.isa.arm64": "x86_64",
                "ro.dalvik.vm.isa.arm": "x86",
                # Keep binfmt_misc disabled by default so container does not alter host binfmt_misc.
                "ro.enable.native.bridge.exec": "0",
                "ro.enable.native.bridge.exec64": "0",
                "ro.vendor.product.cpu.abilist": "x86_64,arm64-v8a,x86,armeabi-v7a,armeabi",
                "ro.vendor.product.cpu.abilist64": "x86_64,arm64-v8a",
                "ro.vendor.product.cpu.abilist32": "x86,armeabi-v7a,armeabi",
            }
        )
    elif arm_translator == "none":
        updates.update(
            {
                "ro.dalvik.vm.native.bridge": "0",
                "ro.enable.native.bridge.exec": "0",
                "ro.enable.native.bridge.exec64": "0",
                "ro.vendor.product.cpu.abilist": "x86_64,x86",
                "ro.vendor.product.cpu.abilist64": "x86_64",
                "ro.vendor.product.cpu.abilist32": "x86",
            }
        )
    else:
        raise ValueError(f"Unsupported arm_translator: {arm_translator}")

    if codec2:
        updates["ro.boot.use_redroid_c2"] = "1"
    if lazy_camera:
        updates["ro.camera.enableLazyHal"] = "true"
    return update_props(vendor_text, updates)


def patch_odm_props(odm_text: str, *, arm_translator: str = "houdini") -> str:
    if arm_translator == "houdini":
        return update_props(
            odm_text,
            {
                "ro.odm.product.cpu.abilist": "x86_64,arm64-v8a,x86,armeabi-v7a,armeabi",
                "ro.odm.product.cpu.abilist64": "x86_64,arm64-v8a",
                "ro.odm.product.cpu.abilist32": "x86,armeabi-v7a,armeabi",
            },
        )
    if arm_translator == "none":
        return update_props(
            odm_text,
            {
                "ro.odm.product.cpu.abilist": "x86_64,x86",
                "ro.odm.product.cpu.abilist64": "x86_64",
                "ro.odm.product.cpu.abilist32": "x86",
            },
        )
    raise ValueError(f"Unsupported arm_translator: {arm_translator}")


def strip_non_net_proc_sys_writes(text: str) -> str:
    """Drop writes to host-owned /proc/sys/* knobs (preserving /proc/sys/net/*)."""
    pattern = re.compile(r"^\s*write\s+/proc/sys/(?:kernel|vm|fs|abi|debug|dev|user)/")
    out = [line for line in text.splitlines() if not pattern.match(line)]
    for line in out:
        if re.match(r"^\s*write\s+/proc/sys/", line) and "/proc/sys/net/" not in line:
            raise ValueError(f"Unexpected /proc/sys write remains: {line}")
    return "\n".join(out) + "\n"


def patch_common_rc(text: str) -> str:
    """Adapt redroid.common.rc for PVE: dma_heap perms and /data mountpoint.

    /dev/dma_heap is bind-mounted from the PVE host, so the template's
    `chmod 0444 /dev/dma_heap/system` + `chown system system` degrades the host
    device itself to read-only (and changes its host owner). Codec2's Opus/AAC
    encoders then fail buffer allocation with NO_MEMORY. Keep it world-writable
    instead and leave the host-owned owner untouched.

    Also bind-mount /data onto itself during early-init so KitsuneMagisk's
    check_data() sees /data as a mountpoint and runs post-fs-data.
    """
    updated = strip_non_net_proc_sys_writes(text)
    lines: list[str] = []
    chmod_0666 = False
    chmod_0444 = False
    for line in updated.splitlines():
        if re.match(r"^\s*chown\s+system\s+system\s+/dev/dma_heap/system(?:\s+#.*)?\s*$", line):
            continue
        if re.match(r"^\s*chmod\s+0444\s+/dev/dma_heap/system\s*$", line):
            line = re.sub(r"^(?P<indent>\s*)chmod\s+0444\s+(/dev/dma_heap/system)\s*$", r"\g<indent>chmod 0666 \2", line)
            chmod_0444 = True
        elif re.match(r"^\s*chmod\s+0666\s+/dev/dma_heap/system\s*$", line):
            chmod_0666 = True
        lines.append(line)
    if not chmod_0444 and not chmod_0666:
        raise ValueError("Expected 'chmod 0444 /dev/dma_heap/system' (or already patched) in redroid.common.rc")
    result = "\n".join(lines) + "\n"
    if "mount none /data /data bind" not in result:
        header = "on early-init\n"
        if header not in result:
            raise ValueError("Expected 'on early-init' in redroid.common.rc")
        result = result.replace(header, header + DATA_MOUNT_EARLY_INIT_BLOCK, 1)
    return result


def patch_init_rc(text: str) -> str:
    """Adapt Android 16 init.rc for PVE LXC + mainline kernel."""
    updated = strip_non_net_proc_sys_writes(text)
    updated = "\n".join(
        line for line in updated.splitlines() if line.strip() != "mount sysfs sysfs /sys remount rw nodev"
    ) + "\n"
    updated = updated.replace(
        "mount binder binder /dev/binderfs stats=global",
        "mount binder binder /dev/binderfs",
    )
    if "    exec_start bpfloader\n" in updated:
        updated = updated.replace(
            "    exec_start bpfloader\n",
            "    exec_start holtdroid_netbpfload\n",
        )
    elif "exec_start holtdroid_netbpfload" not in updated:
        raise ValueError("Expected 'exec_start bpfloader' (or already patched) in init.rc")
    # Must sit at the very top of init.rc's early-init: appending to init.environ.rc
    # runs after init.rc:early-init (and after the first linkerconfig failure).
    if "symlink /dev/pts/ptmx /dev/ptmx" not in updated:
        header = "on early-init\n"
        if header not in updated:
            raise ValueError("Expected 'on early-init' in init.rc")
        updated = updated.replace(header, header + PTMX_EARLY_INIT_BLOCK, 1)
    apex_marker = "exec_start apexd-bootstrap"
    if apex_marker in updated:
        ptmx_at = updated.index("symlink /dev/pts/ptmx /dev/ptmx")
        apex_at = updated.index(apex_marker)
        if ptmx_at > apex_at:
            raise ValueError("PTMX fix must precede apexd-bootstrap in init.rc")
    return updated


def patch_cgroups_json(text: str) -> str:
    """Disable cgroup2 memory activation depth so LXC-owned cgroup2 does not fail with EBUSY."""
    data = json.loads(text)
    controllers = data.get("Cgroups2", {}).get("Controllers")
    if not isinstance(controllers, list):
        raise ValueError("Expected Cgroups2.Controllers list in cgroups.json")
    found = False
    for ctrl in controllers:
        if isinstance(ctrl, dict) and ctrl.get("Controller") == "memory":
            ctrl["MaxActivationDepth"] = 0
            found = True
    if not found:
        raise ValueError("Expected 'memory' controller under Cgroups2.Controllers in cgroups.json")
    return json.dumps(data, indent=2) + "\n"


def patch_keystore2_rc(text: str) -> str:
    """Cap keystore2 memlock at LXC host's 8 MiB hard limit while staying above init's 64 KiB default."""
    target = "    rlimit memlock 8388608 8388608"
    pattern = re.compile(r"^\s*rlimit\s+memlock\s+unlimited\s+unlimited\s*$")
    out: list[str] = []
    changed = False
    already = False
    for line in text.splitlines():
        if pattern.match(line):
            out.append(target)
            changed = True
        else:
            if line == target:
                already = True
            out.append(line)
    if not changed and not already:
        raise ValueError("Expected 'rlimit memlock unlimited unlimited' (or already patched) in keystore2.rc")
    return "\n".join(out) + "\n"


def patch_netd_rc(text: str) -> str:
    """Ensure netd retains CAP_BPF on mainline kernels."""
    lines = text.splitlines()
    found = False
    out = []
    for line in lines:
        if line.startswith("    capabilities ") and " NET_ADMIN" in line:
            found = True
            tokens = line.split()
            if "BPF" not in tokens:
                line = line.rstrip() + " BPF"
        out.append(line)
    if not found:
        raise ValueError("Expected capabilities line with NET_ADMIN in netd.rc")
    return "\n".join(out) + "\n"


def patch_servicemanager_rc(text: str, global_ld_preload: str = "") -> str:
    """Preload libholtdroid_selinux.so into servicemanager without dropping global preload."""
    preload = (
        f"{global_ld_preload}:/system/lib64/libholtdroid_selinux.so"
        if global_ld_preload
        else "/system/lib64/libholtdroid_selinux.so"
    )
    target = f"    setenv LD_PRELOAD {preload}"
    out: list[str] = []
    found = False
    skip_next_preload = False
    for line in text.splitlines():
        if skip_next_preload and line.startswith("    setenv LD_PRELOAD "):
            skip_next_preload = False
            continue
        skip_next_preload = False
        out.append(line)
        if line.strip() == "service servicemanager /system/bin/servicemanager":
            found = True
            out.append(target)
            skip_next_preload = True
    if not found:
        raise ValueError("Expected 'service servicemanager /system/bin/servicemanager'")
    return "\n".join(out) + "\n"


def inject_bootanim_rc(text: str | None) -> str:
    """Idempotently inject KitsuneMagisk Next bootstrap block into bootanim.rc."""
    base = text if (text and text.strip()) else FALLBACK_BOOTANIM_RC
    block_re = re.compile(
        re.escape(KITSUNE_RC_BEGIN) + r".*?" + re.escape(KITSUNE_RC_END) + r"\n?",
        re.DOTALL,
    )
    cleaned = block_re.sub("", base).rstrip()
    return cleaned + "\n\n" + KITSUNE_RC_BLOCK


def disable_service_rc(text: str, service_name: str) -> str:
    """Idempotently mark an init.rc service as disabled."""
    lines = text.splitlines()
    out: list[str] = []
    in_service = False
    found = False
    has_disabled = False
    for idx, line in enumerate(lines):
        if line.startswith("service "):
            if in_service and not has_disabled:
                # insert disabled right after header (already emitted earlier)
                pass
            parts = line.split()
            in_service = len(parts) >= 2 and parts[1] == service_name
            has_disabled = False
            out.append(line)
            if in_service:
                found = True
                # peek ahead to see if already disabled in this stanza
                for nxt in lines[idx + 1 :]:
                    if nxt.startswith("service ") or nxt.startswith("on ") or not nxt.strip():
                        break
                    if nxt.strip() == "disabled":
                        has_disabled = True
                        break
                if not has_disabled:
                    out.append("    disabled")
            continue
        out.append(line)
    if not found:
        raise ValueError(f"Service '{service_name}' not found in rc file")
    return "\n".join(out) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_props = sub.add_parser("vendor-props")
    p_props.add_argument("--vendor", required=True, type=Path)
    p_props.add_argument("--system", required=True, type=Path)
    p_props.add_argument("--odm", type=Path)
    p_props.add_argument("--out-vendor", required=True, type=Path)
    p_props.add_argument("--out-odm", type=Path)
    p_props.add_argument("--arm-translator", choices=("houdini", "none"), default="houdini")
    p_props.add_argument("--codec2", choices=("on", "off"), default="on")

    p_sys = sub.add_parser("set-props")
    p_sys.add_argument("--input", required=True, type=Path)
    p_sys.add_argument("--output", required=True, type=Path)
    p_sys.add_argument("pairs", nargs="+", help="KEY=VALUE pairs")

    p_init = sub.add_parser("init-rc")
    p_init.add_argument("--input", required=True, type=Path)
    p_init.add_argument("--output", required=True, type=Path)

    p_common = sub.add_parser("common-rc")
    p_common.add_argument("--input", required=True, type=Path)
    p_common.add_argument("--output", required=True, type=Path)

    p_netd = sub.add_parser("netd-rc")
    p_netd.add_argument("--input", required=True, type=Path)
    p_netd.add_argument("--output", required=True, type=Path)

    p_sm = sub.add_parser("servicemanager-rc")
    p_sm.add_argument("--input", required=True, type=Path)
    p_sm.add_argument("--output", required=True, type=Path)
    p_sm.add_argument("--global-ld-preload", default="")

    p_boot = sub.add_parser("bootanim-rc")
    p_boot.add_argument("--input", type=Path)
    p_boot.add_argument("--output", required=True, type=Path)

    p_dis = sub.add_parser("disable-service")
    p_dis.add_argument("--input", required=True, type=Path)
    p_dis.add_argument("--output", required=True, type=Path)
    p_dis.add_argument("--service", required=True)

    p_cg = sub.add_parser("cgroups-json")
    p_cg.add_argument("--input", required=True, type=Path)
    p_cg.add_argument("--output", required=True, type=Path)

    p_ks = sub.add_parser("keystore2-rc")
    p_ks.add_argument("--input", required=True, type=Path)
    p_ks.add_argument("--output", required=True, type=Path)

    args = parser.parse_args(argv)
    if args.cmd == "vendor-props":
        updated = patch_vendor_props(
            args.vendor.read_text(encoding="utf-8"),
            args.system.read_text(encoding="utf-8"),
            arm_translator=args.arm_translator,
            codec2=(args.codec2 == "on"),
        )
        args.out_vendor.parent.mkdir(parents=True, exist_ok=True)
        args.out_vendor.write_text(updated, encoding="utf-8")
        if args.odm and args.out_odm:
            odm_updated = patch_odm_props(
                args.odm.read_text(encoding="utf-8"),
                arm_translator=args.arm_translator,
            )
            args.out_odm.parent.mkdir(parents=True, exist_ok=True)
            args.out_odm.write_text(odm_updated, encoding="utf-8")
    elif args.cmd == "set-props":
        updates: dict[str, str | None] = {}
        for pair in args.pairs:
            if "=" not in pair:
                raise ValueError(f"Expected KEY=VALUE, got: {pair}")
            k, v = pair.split("=", 1)
            updates[k] = v
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(
            update_props(args.input.read_text(encoding="utf-8"), updates),
            encoding="utf-8",
        )
    elif args.cmd == "init-rc":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(patch_init_rc(args.input.read_text(encoding="utf-8")), encoding="utf-8")
    elif args.cmd == "common-rc":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(
            patch_common_rc(args.input.read_text(encoding="utf-8")),
            encoding="utf-8",
        )
    elif args.cmd == "netd-rc":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(patch_netd_rc(args.input.read_text(encoding="utf-8")), encoding="utf-8")
    elif args.cmd == "servicemanager-rc":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(
            patch_servicemanager_rc(args.input.read_text(encoding="utf-8"), args.global_ld_preload),
            encoding="utf-8",
        )
    elif args.cmd == "bootanim-rc":
        content = args.input.read_text(encoding="utf-8") if (args.input and args.input.exists()) else None
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(inject_bootanim_rc(content), encoding="utf-8")
    elif args.cmd == "disable-service":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(
            disable_service_rc(args.input.read_text(encoding="utf-8"), args.service),
            encoding="utf-8",
        )
    elif args.cmd == "cgroups-json":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(patch_cgroups_json(args.input.read_text(encoding="utf-8")), encoding="utf-8")
    elif args.cmd == "keystore2-rc":
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(patch_keystore2_rc(args.input.read_text(encoding="utf-8")), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
