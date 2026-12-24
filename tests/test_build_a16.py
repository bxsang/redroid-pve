"""Unit tests for Android 16 Path B repack helpers and CLI validation."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TOOLS_DIR = ROOT / "build/android-16/tools"


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


patch_props = load_module("patch_props", TOOLS_DIR / "patch_props.py")


class BuildA16ToolsTests(unittest.TestCase):
    def test_update_props_is_idempotent_and_preserves_comments(self):
        original = "# Header comment\nro.foo=1\nro.dalvik.vm.native.bridge=libnb.so\n"
        updated = patch_props.update_props(
            original,
            {"ro.dalvik.vm.native.bridge": "libhoudini_a16_shim.so", "ro.foo": None, "ro.bar": "2"},
        )
        self.assertIn("# Header comment", updated)
        self.assertNotIn("ro.foo=", updated)
        self.assertIn("ro.dalvik.vm.native.bridge=libhoudini_a16_shim.so", updated)
        self.assertIn("ro.bar=2", updated)
        self.assertEqual(
            updated,
            patch_props.update_props(
                updated,
                {"ro.dalvik.vm.native.bridge": "libhoudini_a16_shim.so", "ro.foo": None, "ro.bar": "2"},
            ),
        )

    def test_vendor_props_houdini_and_codec2(self):
        system_prop = "ro.build.version.sdk=36\n"
        vendor_prop = (
            "ro.dalvik.vm.native.bridge=libnb.so\n"
            "ro.enable.native.bridge.exec=1\n"
            "ro.vendor.product.cpu.abilist=x86_64,x86\n"
        )
        out = patch_props.patch_vendor_props(vendor_prop, system_prop, arm_translator="houdini", codec2=True)
        self.assertIn("ro.dalvik.vm.native.bridge=libhoudini_a16_shim.so", out)
        self.assertIn("ro.enable.native.bridge.exec=0", out)
        self.assertIn("ro.enable.native.bridge.exec64=0", out)
        self.assertIn("ro.boot.use_redroid_c2=1", out)
        self.assertIn("persist.sys.fuse.bpf.override=false", out)
        self.assertIn("pm.dexopt.first-boot=skip", out)
        self.assertIn("pm.dexopt.disable_bg_dexopt=true", out)
        self.assertIn("ro.vendor.product.cpu.abilist=x86_64,arm64-v8a,x86,armeabi-v7a,armeabi", out)
        self.assertEqual(
            out,
            patch_props.patch_vendor_props(out, system_prop, arm_translator="houdini", codec2=True),
        )

    def test_vendor_props_none_translator_and_no_codec2(self):
        out = patch_props.patch_vendor_props("", "ro.build.version.sdk=36\n", arm_translator="none", codec2=False)
        self.assertIn("ro.dalvik.vm.native.bridge=0", out)
        self.assertNotIn("ro.boot.use_redroid_c2=", out)
        self.assertIn("ro.vendor.product.cpu.abilist=x86_64,x86", out)

    def test_init_rc_patching(self):
        raw = (
            "on early-init\n"
            "    mount sysfs sysfs /sys remount rw nodev\n"
            "    write /proc/sys/kernel/sysrq 0\n"
            "    write /proc/sys/net/core/rmem_max 1048576\n"
            "    mount binder binder /dev/binderfs stats=global\n"
            "    exec_start apexd-bootstrap\n"
            "    exec_start bpfloader\n"
        )
        out = patch_props.patch_init_rc(raw)
        self.assertNotIn("mount sysfs sysfs /sys remount rw nodev", out)
        self.assertNotIn("write /proc/sys/kernel/sysrq", out)
        self.assertIn("write /proc/sys/net/core/rmem_max 1048576", out)
        self.assertIn("mount binder binder /dev/binderfs\n", out)
        self.assertIn("exec_start holtdroid_netbpfload\n", out)
        self.assertLess(
            out.index("symlink /dev/pts/ptmx /dev/ptmx"),
            out.index("exec_start apexd-bootstrap"),
        )
        self.assertEqual(out, patch_props.patch_init_rc(out))

    def test_cgroups_json_and_keystore2_rc_patching(self):
        cgroups_raw = (
            '{\n'
            '  "Cgroups2": {\n'
            '    "Controllers": [\n'
            '      {"Controller": "freezer", "Path": "."},\n'
            '      {"Controller": "memory", "Path": ".", "NeedsActivation": true, "MaxActivationDepth": 3}\n'
            '    ]\n'
            '  }\n'
            '}\n'
        )
        cg_out = patch_props.patch_cgroups_json(cgroups_raw)
        self.assertIn('"MaxActivationDepth": 0', cg_out)
        self.assertEqual(cg_out, patch_props.patch_cgroups_json(cg_out))
        with self.assertRaises(ValueError):
            patch_props.patch_cgroups_json('{"Cgroups2": {"Controllers": [{"Controller": "freezer"}]}}')

        ks_raw = "service keystore2 /system/bin/keystore2 /data/misc/keystore\n    rlimit memlock unlimited unlimited\n"
        ks_out = patch_props.patch_keystore2_rc(ks_raw)
        self.assertIn("    rlimit memlock 8388608 8388608\n", ks_out)
        self.assertNotIn("unlimited", ks_out)
        self.assertEqual(ks_out, patch_props.patch_keystore2_rc(ks_out))
        with self.assertRaises(ValueError):
            patch_props.patch_keystore2_rc("service keystore2 /system/bin/keystore2\n    user keystore\n")

    def test_common_rc_patching(self):
        raw = (
            "on early-init\n"
            "    write /proc/sys/kernel/sysrq 0\n"
            "    write /proc/sys/net/ipv4/ip_forward 1\n"
            "    chmod 0444 /dev/dma_heap/system\n"
            "    chown system system /dev/dma_heap/system\n"
        )
        out = patch_props.patch_common_rc(raw)
        self.assertNotIn("write /proc/sys/kernel/sysrq", out)
        self.assertIn("write /proc/sys/net/ipv4/ip_forward 1", out)
        self.assertIn("    mount none /data /data bind\n", out)
        self.assertLess(
            out.index("    mount none /data /data bind\n"),
            out.index("chmod 0666 /dev/dma_heap/system\n"),
        )
        self.assertIn("chmod 0666 /dev/dma_heap/system\n", out)
        self.assertNotIn("chmod 0444 /dev/dma_heap/system", out)
        self.assertNotIn("chown system system /dev/dma_heap/system", out)
        self.assertEqual(out, patch_props.patch_common_rc(out))
        self.assertEqual(out.count("mount none /data /data bind"), 1)
        with self.assertRaises(ValueError):
            patch_props.patch_common_rc("on early-init\n    start foo\n")
        with self.assertRaises(ValueError):
            patch_props.patch_common_rc("on boot\n    chmod 0444 /dev/dma_heap/system\n")

    def test_app_process_wrapper(self):
        import os

        wrapper = ROOT / "build/android-16/rc/app_process.sh"
        text = wrapper.read_text(encoding="utf-8")
        self.assertIn('exec /system/bin/app_process64 "$@"\n', text)
        syntax = subprocess.run(["sh", "-n", str(wrapper)], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)
        dockerfile = (ROOT / "build/android-16/Dockerfile").read_text(encoding="utf-8")
        self.assertIn('[ "$(readlink system/bin/app_process)" = app_process64 ]', dockerfile)
        self.assertIn("cp /rc/app_process.sh /out/system/bin/app_process", dockerfile)
        self.assertIn("/out/system/bin/app_process /out/system/bin/holtdroid-xtables", dockerfile)

        shim = "/system/lib64/libholtdroid_ashmem.so"
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            fake_bin = base / "app_process64"
            fake_bin.write_text('#!/bin/sh\nprintf "LD_PRELOAD=%s ARGS=%s\\n" "${LD_PRELOAD:-}" "$*"\n', encoding="utf-8")
            fake_bin.chmod(0o755)
            test_wrapper = base / "app_process"
            test_wrapper.write_text(text.replace("/system/bin/app_process64", str(fake_bin)), encoding="utf-8")
            test_wrapper.chmod(0o755)

            cases = [
                (None, f"LD_PRELOAD={shim} ARGS=foo bar\n"),
                ("/system/lib64/libfoo.so", f"LD_PRELOAD={shim}:/system/lib64/libfoo.so ARGS=foo bar\n"),
                (shim, f"LD_PRELOAD={shim} ARGS=foo bar\n"),
            ]
            for preload, expected in cases:
                with self.subTest(ld_preload=preload):
                    env = {k: v for k, v in os.environ.items() if k != "LD_PRELOAD"}
                    if preload is not None:
                        env["LD_PRELOAD"] = preload
                    res = subprocess.run(["sh", str(test_wrapper), "foo", "bar"], env=env, capture_output=True, text=True)
                    self.assertEqual(res.returncode, 0, res.stderr)
                    self.assertEqual(res.stdout, expected)

    def test_netd_and_servicemanager_rc_patching(self):
        netd = "service netd /system/bin/netd\n    capabilities CHOWN NET_ADMIN\n"
        netd_out = patch_props.patch_netd_rc(netd)
        self.assertIn("capabilities CHOWN NET_ADMIN BPF", netd_out)
        self.assertEqual(netd_out, patch_props.patch_netd_rc(netd_out))

        sm = "service servicemanager /system/bin/servicemanager\n    class core animation\n"
        sm_out = patch_props.patch_servicemanager_rc(sm, "/system/lib64/libholtdroid_ashmem.so")
        self.assertIn(
            "setenv LD_PRELOAD /system/lib64/libholtdroid_ashmem.so:/system/lib64/libholtdroid_selinux.so",
            sm_out,
        )
        self.assertEqual(
            sm_out,
            patch_props.patch_servicemanager_rc(sm_out, "/system/lib64/libholtdroid_ashmem.so"),
        )

    def test_bootanim_rc_injection_is_idempotent(self):
        base = "service bootanim /system/bin/bootanimation\n    disabled\n"
        once = patch_props.inject_bootanim_rc(base)
        twice = patch_props.inject_bootanim_rc(once)
        self.assertEqual(once, twice)
        self.assertEqual(once.count(patch_props.KITSUNE_RC_BEGIN), 1)
        self.assertIn("kitsune-boot.sh prepare", once)
        fallback = patch_props.inject_bootanim_rc(None)
        self.assertIn("service bootanim /system/bin/bootanimation", fallback)
        self.assertIn("kitsune-boot.sh boot-complete", fallback)

    def test_disable_service_is_idempotent(self):
        rc = "service incidentd /system/bin/incidentd\n    class main\n"
        once = patch_props.disable_service_rc(rc, "incidentd")
        twice = patch_props.disable_service_rc(once, "incidentd")
        self.assertEqual(once, twice)
        self.assertEqual(once.count("    disabled"), 1)

    def test_vhdx_extract_and_lpunpack_reject_invalid_inputs(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "bad.img"
            bad.write_bytes(b"\x00" * 16384)
            r1 = subprocess.run(
                ["python3", str(TOOLS_DIR / "vhdx_extract.py"), str(bad), str(Path(tmp) / "out.raw")],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(r1.returncode, 0)
            self.assertIn("Not a VHDX file", r1.stderr)

            r2 = subprocess.run(
                ["python3", str(TOOLS_DIR / "lpunpack.py"), str(bad), "product", str(Path(tmp) / "p.img")],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(r2.returncode, 0)
            self.assertIn("not an LP super partition", r2.stderr)

    def test_builder_cli_help_and_invalid_option(self):
        script = ROOT / "build/mk-pve-template-a16.sh"
        if not script.exists():
            self.skipTest("mk-pve-template-a16.sh not yet created")
        r_help = subprocess.run(["bash", str(script), "--help"], capture_output=True, text=True)
        self.assertEqual(r_help.returncode, 0, r_help.stderr)
        self.assertIn("--arm-translator", r_help.stdout)
        self.assertIn("--launcher", r_help.stdout)
        self.assertIn("--browser", r_help.stdout)
        for bad_args in (["--unknown-flag"], ["--launcher", "foo"], ["--browser", "foo"]):
            with self.subTest(bad_args=bad_args):
                r_bad = subprocess.run(["bash", str(script), *bad_args], capture_output=True, text=True)
                self.assertNotEqual(r_bad.returncode, 0)

    def test_pve_apply_defaults_script(self):
        import os

        script = ROOT / "build/android-16/rc/pve-apply-defaults.sh"
        for sh_bin in ("bash", "sh"):
            res = subprocess.run([sh_bin, "-n", str(script)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)

        dockerfile = (ROOT / "build/android-16/Dockerfile").read_text(encoding="utf-8")
        self.assertIn("cp /rc/pve-defaults.rc system/etc/init/pve-defaults.rc", dockerfile)
        self.assertIn("/out/system/bin/pve-apply-defaults.sh", dockerfile)
        self.assertIn("chmod 755 /out/system/bin/pve-apply-defaults.sh", dockerfile)
        self.assertIn("for pdir in gapps chrome launcher; do", dockerfile)

        rendered = (
            script.read_text(encoding="utf-8")
            .replace("@DEFAULT_LAUNCHER_PKG@", "app.lawnchair")
            .replace("@DEFAULT_LAUNCHER_COMPONENT@", "app.lawnchair/app.lawnchair.LawnchairLauncher")
            .replace("@DEFAULT_BROWSER_PKG@", "com.android.chrome")
        )
        self.assertNotIn("@DEFAULT_", rendered)

        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            bin_dir = base / "bin"
            bin_dir.mkdir()
            calls_log = base / "calls.log"
            pm_count = base / "pm.count"
            marker = base / "state/defaults.applied"
            runner = base / "pve-apply-defaults.sh"
            runner.write_text(rendered, encoding="utf-8")
            runner.chmod(0o755)

            for name, body in (
                ("pm", f'echo "pm $*" >> "{calls_log}"\nexit 0\n'),
                ("cmd", f'echo "cmd $*" >> "{calls_log}"\nexit 0\n'),
                ("am", f'echo "am $*" >> "{calls_log}"\nexit 0\n'),
                ("log", f'echo "log $*" >> "{calls_log}"\nexit 0\n'),
            ):
                tool = bin_dir / name
                tool.write_text("#!/bin/sh\n" + body, encoding="utf-8")
                tool.chmod(0o755)

            env = dict(
                os.environ,
                PATH=f"{bin_dir}:{os.environ['PATH']}",
                PVE_DEFAULTS_MARKER=str(marker),
                PVE_DEFAULTS_MAX_WAIT="3",
                PVE_DEFAULTS_SLEEP="0",
            )
            r1 = subprocess.run(["sh", str(runner)], env=env, capture_output=True, text=True)
            self.assertEqual(r1.returncode, 0, r1.stderr)
            logged = calls_log.read_text(encoding="utf-8")
            self.assertIn("cmd role add-role-holder --user 0 android.app.role.HOME app.lawnchair", logged)
            self.assertIn("cmd package set-home-activity --user 0 app.lawnchair/app.lawnchair.LawnchairLauncher", logged)
            self.assertIn("am start --user 0 -a android.intent.action.MAIN -c android.intent.category.HOME", logged)
            self.assertIn("cmd role add-role-holder --user 0 android.app.role.BROWSER com.android.chrome", logged)
            self.assertEqual(marker.read_text(encoding="utf-8").strip(), "launcher=app.lawnchair;browser=com.android.chrome")

            # Second run must skip all calls when marker matches.
            calls_log.write_text("", encoding="utf-8")
            r2 = subprocess.run(["sh", str(runner)], env=env, capture_output=True, text=True)
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertEqual(calls_log.read_text(encoding="utf-8"), "")

            # Retry case: fail pm once, succeed on second attempt.
            marker.unlink()
            calls_log.write_text("", encoding="utf-8")
            (bin_dir / "pm").write_text(
                f'#!/bin/sh\n'
                f'echo "pm $*" >> "{calls_log}"\n'
                f'c=0; [ -f "{pm_count}" ] && c=$(cat "{pm_count}")\n'
                f'c=$((c + 1)); echo "$c" > "{pm_count}"\n'
                f'[ "$c" -ge 3 ]\n',
                encoding="utf-8",
            )
            (bin_dir / "pm").chmod(0o755)
            r3 = subprocess.run(["sh", str(runner)], env=env, capture_output=True, text=True)
            self.assertEqual(r3.returncode, 0, r3.stderr)
            self.assertTrue(marker.exists())
            self.assertIn("cmd role add-role-holder --user 0 android.app.role.HOME app.lawnchair", calls_log.read_text(encoding="utf-8"))
            self.assertIn("cmd role add-role-holder --user 0 android.app.role.BROWSER com.android.chrome", calls_log.read_text(encoding="utf-8"))

    def test_pve_gpu_config_sysfs_fallback_and_intel_mapping(self):
        script = ROOT / "build/android-16/rc/pve-gpu-config.sh"
        syntax = subprocess.run(["bash", "-n", str(script)], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dev_dir = root / "sys/class/drm/renderD128/device"
            dev_dir.mkdir(parents=True)
            (dev_dir / "uevent").write_text("DRIVER=i915\nPCI_CLASS=30000\n", encoding="utf-8")
            dbg_dir = root / "sys/kernel/debug/dri/128"
            dev2 = root / "sys/class/drm/renderD129/device"
            dev2.mkdir(parents=True)
            (dev2 / "driver").symlink_to("/sys/bus/pci/drivers/xe")

            shell_test = f"""
set -euo pipefail
export PVE_GPU_CONFIG_SOURCE_ONLY=1
export PVE_SYSFS_ROOT="{root}"
props=""
setprop() {{ props="${{props}}$1=$2\n"; }}
getprop() {{ [ "$1" = ro.boot.redroid_fps ] && echo 60 || true; }}
source "{script}"
d1=$(detect_drm_driver /dev/dri/renderD128)
d2=$(detect_drm_driver /dev/dri/renderD129)
[ "$d1" = i915 ]
[ "$d2" = xe ]
setup_vulkan "$d1"
setup_vulkan "$d2"
gpu_setup_host
mkdir -p "{dbg_dir}"
echo "amdgpu dev=0000:01:00.0" > "{dbg_dir}/name"
d3=$(detect_drm_driver /dev/dri/renderD128)
[ "$d3" = amdgpu ]
setup_vulkan "$d3"
printf "%b" "$props"
"""
            res = subprocess.run(["bash", "-c", shell_test], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)
            lines = res.stdout.splitlines()
            self.assertEqual(lines.count("ro.hardware.vulkan=intel"), 2)
            self.assertIn("ro.hardware.vulkan=radeon", lines)
            self.assertIn("ro.hardware.gralloc=cros", lines)
            self.assertNotIn("ro.boot.redroid_fps=30", lines)


if __name__ == "__main__":
    unittest.main()
