# Android 16 Repack/Overlay 模板（Path B）

本文档说明 [build/mk-pve-template-a16.sh](../build/mk-pve-template-a16.sh) 与 `build/android-16/` 的架构、构建方式、PVE 部署步骤（以 **Privileged LXC + Intel Core i7-8700K / UHD 630 + 静态 IPv4** 为目标）及已知边界。

## 为什么采用 Path B

完整编译 AOSP 16 通常需要 350–500 GB 磁盘与 32–64 GB 内存。Path B 以官方 `docker.io/redroid/redroid:16.0.0-latest`（固定 digest）为基础镜像，通过 Docker 多阶段构建在用户态交叉编译兼容垫片与 Mesa Vulkan 驱动，并在打包阶段注入所需的运行组件，仅需约 10–15 GB 临时空间即可产出 `.tar.zst` PVE LXC 模板。

仓库中 **不包含任何专有二进制**（APK、`.so`、`.img`、`.7z`、`.vhdx`、`.tar.zst`）。所有第三方/专有资源均在构建时按固定校验值下载到 `out/cache/`（已被 `.gitignore` 忽略）。

## 集成组件与上游来源

| 组件 | 来源 | 作用 |
| --- | --- | --- |
| 基础根文件系统 | `docker.io/redroid/redroid@sha256:d89f520484bd16aac244e9832a150f72a8b9296f0b4439f3667c8181d1f3b77f` | Android 16 (`BP2A.250605.031.A3`, SDK 36, `zygote64_32`) |
| 内核兼容垫片 | [holtdroid/holtdroid-redroid](https://github.com/holtdroid/holtdroid-redroid)（Apache-2.0） | `libholtdroid_ashmem.so`（主线内核 ashmem-memfd ioctl）、`libholtdroid_uname.so`（向 `netbpfload` 上报 6.12 LTS）、`libholtdroid_selinux.so`（禁用 SELinux 时避免 `servicemanager` 反复重载策略）、`holtdroid-iptables-restore` |
| Vulkan 驱动 | Mesa `26.2.5`（NDK `r28c`, `-Dandroid-strict=false`） | 编译 `vulkan.intel.so`（anv，支持 Intel UHD 630）与 `vulkan.radeon.so`（radv） |
| ARM64/ARM32 翻译 | WSABuilds LTS #8（`14.0.0_z.GoogleGame_com1.3` / `14.0.0_y.GoogleGame_com1.3`，有效期至 2028-07-01）+ [WSA-AOSP16](https://github.com/JasonHuang79/WSA-AOSP16) `houdini_a16_shim.c`（MIT） | NativeBridge v8→v6 兼容桥 + ThinLTO `linker64` 符号解析，支持 `arm64-v8a` 与 `armeabi-v7a`；默认关闭 `binfmt_misc` 以免改动宿主 |
| GApps (`x86_64`) | Google 官方 SDK `google_apis_playstore` `x86_64-36_r07.zip` | 提取 7 个原生 x86_64 API 36 特权 APK（跳过模拟器 `oat/`）及 11 个权限/sysconfig/default-permissions XML |
| 默认桌面（Lawnchair） | [LawnchairLauncher/lawnchair](https://github.com/LawnchairLauncher/lawnchair)（`v16.0.0-beta1.0`，Apache-2.0） | 安装到 `/system/product/app/Lawnchair/Lawnchair.apk`（含原生 `x86_64` 库）；保留 `Launcher3QuickStep` 以维持 Android 16 最近任务/概览，通过 `pve-apply-defaults.sh` 在首次开机设为默认 `HOME` |
| 预装浏览器（Google Chrome） | 同上 Google 官方 SDK `x86_64-36_r07.zip` | 解压 `Chrome.apk.gz` 与配套 `TrichromeLibrary.apk.gz` 到 `/system/product/app/`（原生 `x86_64`），并通过 `pve-apply-defaults.sh` 在首次开机设为默认 `BROWSER` |
| Root | [Jordan231111/KitsuneMagisk](https://github.com/Jordan231111/KitsuneMagisk)（Release `31024`） | 参考 [AmanCode22/waydroidsu](https://github.com/AmanCode22/waydroidsu) 通过 `bootanim.rc` + `/system/etc/init/magisk/kitsune-boot.sh` 引导（Manager 包名 `io.github.jordan231111.magisk`） |
| Opus / Codec2 | 上游 `redroid-c2` + `com.android.media.swcodec.apex`（`c2.android.opus.encoder`） | 启用 `ro.boot.use_redroid_c2=1`、`debug.stagefright.c2-poolmask`（配合 `gralloc=cros` 与宿主 `/dev/dma_heap` 挂载） |
| PVE LXC 适配 | 本仓库 `0001` 补丁迁移 | `post-fs-data.redroid.sh`（memfd、卸载重复 `/dev/pts` 与 `/proc`、`linkerconfig`、`/dev/tty`）、`init.rc` 移除 `stats=global` 与非网络 `/proc/sys/` 写入、`persist.sys.fuse.bpf.override=false`、`mkshrc` 关闭 `TOSTOP` |

> **许可证说明**：`libhoudini`、Google Play Services/Play Store 及 Google Chrome/TrichromeLibrary APK 属于专有组件；本仓库只包含构建脚本与开源垫片源码，请自行确认再分发合规性。

## 构建命令

依赖：`docker`（含 `buildx`）、`curl`、`unzip`、`gzip`、`zstd`、`python3`、`debugfs`（`e2fsprogs`）、`7z`（`p7zip-full`）、`fsck.erofs`（`erofs-utils`）。

```bash
# 默认完整构建（Mesa Vulkan + Houdini 14 + SDK GApps + Lawnchair 16 + Google Chrome + KitsuneMagisk Next + Codec2/Opus）
bash build/mk-pve-template-a16.sh --output out/redroid16_x86_64_pve_template.tar.zst

# 查看全部可选项（支持 --arm-translator none、--gapps none、--launcher stock、--browser stock、--root none、--no-mesa、--codec2 off、--gralloc gbm）
bash build/mk-pve-template-a16.sh --help
```

构建完成后在输出目录生成三个文件：
- `redroid16_x86_64_pve_template.tar.zst`
- `redroid16_x86_64_pve_template.tar.zst.sha256`
- `redroid16_x86_64_pve_template.tar.zst.manifest.json`

## PVE 部署与启动（Intel Core i7-8700K / Privileged LXC）

Path B 未重编 AOSP `init`，非特权容器仍可能触发 `mmap_rnd_bits` / `kptr_restrict` / `uevent_socket` 等启动限制，因此建议先使用 **特权 CT（`UNPRIVILEGED=0`）+ 静态 IPv4 + 宿主 GPU（`host`）**。

```bash
# 1. 上传模板到 PVE 模板缓存目录并校验
sha256sum -c redroid16_x86_64_pve_template.tar.zst.sha256
mv redroid16_x86_64_pve_template.tar.zst /var/lib/vz/template/cache/

# 2. 安装/更新官方运行时（1.2.4：host/guest 均挂载 /dev/dma_heap；特权 CT 保持 sys:mixed 并仅放开 /sys/devices/virtual/block 读写）
sudo ./deploy/install-hooks.sh

# 3. 使用空闲 VMID 创建特权 CT（第 9 个位置参数为 0 表示 privileged）
sudo pve-create-redroid 205 192.168.100.205/24 192.168.100.1 6 6144 1024 32 \
  /var/lib/vz/template/cache/redroid16_x86_64_pve_template.tar.zst 0 host
```

> 若宿主 GPU render node 不是 `/dev/dri/renderD128`，创建时追加 `--no-start`，再执行 `sudo pve-configure-redroid <VMID> --gpu-mode host --gpu-node /dev/dri/renderD<N>` 后 `pct start <VMID>`。

## 真机验收清单（在 PVE 节点执行）

1. **开机与内核兼容**：`pct exec <VMID> -- /system/bin/getprop sys.boot_completed` 返回 `1`，`logcat` 中无 `no ashmem-memfd compat support` 或持续崩溃服务。
2. **Intel UHD 630 硬件渲染**：检查 `getprop ro.hardware.vulkan`（应为 `intel`）、`getprop ro.hardware.gralloc`（应为 `cros`）、`getprop ro.hardware.egl`（应为 `mesa`）与 `dumpsys SurfaceFlinger | grep GLES`。
3. **Opus 音频与 Codec2**：执行 `scrcpy -s <IP>:5555 --list-encoders`，确认列出 `c2.android.opus.encoder` 并测试音频播放正常。
4. **Intel Houdini 14**：确认 `getprop ro.dalvik.vm.native.bridge` 为 `libhoudini_a16_shim.so`，安装并启动一个纯 `arm64-v8a` APK 和一个 `armeabi-v7a` APK，确认无 `SIGABRT` / `SIGSEGV`。
5. **GApps / Play 商店**：确认 `pm path com.google.android.gms` 与 `pm path com.android.vending` 正常，登录 Google 账号后可从 Play 商店安装应用。
6. **KitsuneMagisk Next**：确认 `pm path io.github.jordan231111.magisk` 与 `/sbin/magisk -v` 正常，重启 CT 后验证守护进程恢复；**Zygisk 在无 SELinux 的 Android 16 容器上属实验性特性，需单独实测模块注入情况**。
7. **Lawnchair 与 Google Chrome**：确认 `cmd role get-role-holders android.app.role.HOME` 返回 `app.lawnchair`、`cmd role get-role-holders android.app.role.BROWSER` 返回 `com.android.chrome`，且 Chrome 能正常打开网页。

## 启动修复与运行时收紧（v0.1.2 / 运行时 1.2.4）

`a16-v0.1.0-preview` 在 PVE 特权 LXC 上卡在 early-init：`perform_apex_config --bootstrap` 与 post-fs-data 的 `perform_apex_config` 调用 `linkerconfig` 时日志报 `linkerconfig terminated by exit(255)`（约 1 秒后），随后 `keystore2` 因 `libandroidicu.so` 无法链接而 4 次崩溃触发 `InitFatalReboot`。

根因：LXC 启动时在 `/dev/ptmx` 上挂了一份指向 LXC 自己 devpts（`newinstance`）的 bind mount；Android 16 的 first-stage init 又在 `/dev/pts` 上叠挂了第二个 devpts。特权 LXC 有 `CAP_SYS_ADMIN`，所以这次 mount 成功，`/dev/ptmx` 仍指向旧实例，新分配的 pty slave 不出现在 `/dev/pts` 里。`init` 的 `logwrap_fork_execvp`（只有 `linkerconfig` 走它；`exec` 服务不走）在子进程 `open("/dev/pts/N")` 失败后 `_exit(-1)`，父进程 poll 1 秒超时后读到 `exit(255)`，因此 `linkerconfig` 从未执行，`/linkerconfig/*/ld.config.txt` 一直是 `init.rc` 写入的 1 字节占位 `#`。

所有启动修复已统一收口至 `build/android-16/`（`tools/patch_props.py`、`rc/patch-rc.sh`、`rc/pve-post-fs-data.sh` 与 `Dockerfile`，并由单元测试覆盖；旧的临时 Perl 修补脚本已移除）：

1. `/system/etc/init/hw/init.rc`：在第一个 `on early-init` 块最开头（`exec_start apexd-bootstrap` 之前）插入 `umount /dev/ptmx; rm /dev/ptmx; symlink /dev/pts/ptmx /dev/ptmx; chmod 0666 /dev/pts/ptmx`，使 `/dev/ptmx` 与 `/dev/pts` 指向同一个 devpts 实例；同时移除 `mount sysfs sysfs /sys remount rw nodev`，避免 `init` 尝试将 `sys:mixed` 重挂为全量读写。
2. `/system/etc/cgroups.json`：通过 JSON 解析将 `Cgroups2.Controllers` 中 `memory` 控制器的 `MaxActivationDepth` 置为 `0`，避免 LXC 已挂 cgroup2 时的 `EBUSY` / `Activation of cgroup controller +memory failed`。
3. `/system/etc/init/keystore2.rc`：将 `rlimit memlock unlimited unlimited` 调整为 `8388608 8388608`（8 MiB），匹配 LXC 宿主 hard limit，同时高于 `init.rc` 的 64 KiB 默认值。
4. `/vendor/bin/post-fs-data.redroid.sh`：卸载重复 `/dev/pts` 后补 `chmod 0666 /dev/pts/ptmx`；`linkerconfig` 仅在 `/linkerconfig/ld.config.txt` 缺失或大小 ≤ 16 字节时作为回退执行，避免覆盖 `init` 已生成的配置。
5. 运行时 `1.2.4`（`deploy/pve-configure-redroid.py` + `deploy/redroid-pve-hook.sh`）：取代 `1.2.3` 的全量 `sys:rw`。所有 CT 统一渲染 `lxc.mount.auto: proc:rw sys:mixed cgroup:rw`，特权 CT 仅在挂载 Hook 中将 `/sys/devices/virtual/block` 单独 bind-mount 为读写，满足 AOSP 16 `apexd` 写入 `/sys/block/loopN/queue/read_ahead_kb` 的需求，同时保持 CPU、PCI、kernel、物理磁盘及电源节点只读。

## 音频与 KitsuneMagisk 修复（v0.1.3）

`a16-v0.1.2` 上 `scrcpy` 默认 Opus 与 AAC 编码器均在 `native_start` 抛 `MediaCodec$CodecException`，logcat 报 `CCodecBufferChannel: [c2.android.opus.encoder] start: cannot allocate memory at all` / `NO_MEMORY`；同时 KitsuneMagisk Manager 在申请 root 时会被 `magiskd` 自动卸载。根因与修法：

1. `/vendor/etc/init/redroid.common.rc`：把 `/dev/dma_heap/system` 的 `chmod 0444` 改为 `chmod 0666`，并删除 `chown system system /dev/dma_heap/system`。`/dev/dma_heap` 是从 PVE 宿主 bind-mount 进容器的设备节点，原来的 `chmod/chown` 会改到宿主设备本身（宿主 `/dev/dma_heap/system` 变成 0444），导致 Codec2 进程无法以 `O_RDWR` 打开。
2. `/system/bin/app_process`：改为 `#!/system/bin/sh` 包装脚本，先 `export LD_PRELOAD=/system/lib64/libholtdroid_ashmem.so`（保留已有项且不重复），再 `exec /system/bin/app_process64 "$@"`；`app_process64` 本身保持不变，zygote 等仍由 init 直接拉起带全局 preload。原因是 `scrcpy-server` 通过 `adb shell ... app_process` 运行，子进程由 adbd 派生，既没有 zygote 的 `LD_PRELOAD`，adbd 又会剥离 shell 环境变量，导致 ashmem-memfd 兼容垫片缺失（`ashmem: ioctl(ASHMEM_GET_SIZE) ... no ashmem-memfd compat support`、`FMQ: mmap failed: 9`）。
3. `/vendor/etc/init/redroid.common.rc`：在 `on early-init` 开头插入 `mount none /data /data bind`。KitsuneMagisk `31024` 守护进程的 `check_data()` 要求 `/data` 在 `/proc/mounts` 中是独立挂载点，否则跳过 `post-fs-data`、不读取 `/sbin/stub.apk` 的签名信任证书，在 Manager 申请 root 时报 `pkg: APK signature mismatch` 并自动调用 `pm_uninstall` 卸载应用。

以上三项由 `build/android-16/tools/patch_props.py`（`common-rc`）与 `build/android-16/rc/app_process.sh` 在模板构建时自动写入，并由 `tests/test_build_a16.py` 覆盖；以上本地修补已在 CT 110 验证（scrcpy 视频+Opus 音频、KitsuneMagisk Manager 与 root 均正常），待重编 `a16-v0.1.3` 模板后复测。

## 已知边界

- **Loop 设备占用**：单个 Android 16 CT 约占用 35–39 个 loop 设备（用于挂载系统 APEX 镜像，如 `com.android.runtime`、`com.android.media.swcodec` 等）。并发运行多个 Android 16 CT 前需确认宿主机可用 loop 设备上限（如内核参数 `loop.max_loop`）充足，否则启动新 CT 会报 `Failed to open loopback device`，停止 CT 后会释放对应 loop 设备。
- 不含本仓库针对 AOSP 13 编译的 `0007`/`0008`（原生 DHCP）、`0010`/`0011`（蜂窝 RIL）、`0012`/`0013`（虚拟 Wi-Fi）及 `0014`/`0015`（`FLAG_SECURE` 绕过）补丁；DHCP 创建检查会正确拒绝此模板，请使用静态 IPv4。
- 默认 `ro.enable.native.bridge.exec=0` / `exec64=0`，避免容器向宿主共享 `binfmt_misc` 注册 ARM 解释器；ARM APK 内 `.so` 仍正常通过 NativeBridge 运行，仅直接执行独立 ARM CLI 可执行文件不受支持。
- 强反作弊/JNI Hook 加固应用在 x86 翻译层下仍可能闪退。
- `a16-v0.1.2` 启动修复与运行时 `1.2.4`（收紧后的 `sys:mixed` + `/sys/devices/virtual/block` 方案）均已在真实 PVE 节点完成开机验收（Privileged CT + Intel UHD 630 / GLES 3.2、Houdini 14、GApps、KitsuneMagisk Next、Opus/Codec2、ADB 5555）；`a16-v0.1.3` 的音频与 KitsuneMagisk 修复（`dma_heap` 0666、`app_process` preload 包装脚本、`/data` bind-mount）已在 CT 110 本地验证，待重编模板复测。
