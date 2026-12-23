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
| Root | [Jordan231111/KitsuneMagisk](https://github.com/Jordan231111/KitsuneMagisk)（Release `31024`） | 参考 [AmanCode22/waydroidsu](https://github.com/AmanCode22/waydroidsu) 通过 `bootanim.rc` + `/system/etc/init/magisk/kitsune-boot.sh` 引导（Manager 包名 `io.github.jordan231111.magisk`） |
| Opus / Codec2 | 上游 `redroid-c2` + `com.android.media.swcodec.apex`（`c2.android.opus.encoder`） | 启用 `ro.boot.use_redroid_c2=1`、`debug.stagefright.c2-poolmask`（配合 `gralloc=cros` 与宿主 `/dev/dma_heap` 挂载） |
| PVE LXC 适配 | 本仓库 `0001` 补丁迁移 | `post-fs-data.redroid.sh`（memfd、卸载重复 `/dev/pts` 与 `/proc`、`linkerconfig`、`/dev/tty`）、`init.rc` 移除 `stats=global` 与非网络 `/proc/sys/` 写入、`persist.sys.fuse.bpf.override=false`、`mkshrc` 关闭 `TOSTOP` |

> **许可证说明**：`libhoudini` 与 Google Play Services/Play Store APK 属于专有组件；本仓库只包含构建脚本与开源垫片源码，请自行确认再分发合规性。

## 构建命令

依赖：`docker`（含 `buildx`）、`curl`、`unzip`、`zstd`、`python3`、`debugfs`（`e2fsprogs`）、`7z`（`p7zip-full`）、`fsck.erofs`（`erofs-utils`）。

```bash
# 默认完整构建（Mesa Vulkan + Houdini 14 + SDK GApps + KitsuneMagisk Next + Codec2/Opus）
bash build/mk-pve-template-a16.sh --output out/redroid16_x86_64_pve_template.tar.zst

# 查看全部可选项（支持 --arm-translator none、--gapps none、--root none、--no-mesa、--codec2 off、--gralloc gbm）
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

# 2. 安装/更新官方运行时（1.2.3：统一为 host/guest 均挂载 /dev/dma_heap）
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

## v0.1.2 启动修复（PTY / cgroup / memlock / sysfs）

`a16-v0.1.0-preview` 在 PVE 特权 LXC 上卡在 early-init：`perform_apex_config --bootstrap` 与 post-fs-data 的 `perform_apex_config` 调用 `linkerconfig` 时日志报 `linkerconfig terminated by exit(255)`（约 1 秒后），随后 `keystore2` 因 `libandroidicu.so` 无法链接而 4 次崩溃触发 `InitFatalReboot`。

根因：LXC 启动时在 `/dev/ptmx` 上挂了一份指向 LXC 自己 devpts（`newinstance`）的 bind mount；Android 16 的 first-stage init 又在 `/dev/pts` 上叠挂了第二个 devpts。特权 LXC 有 CAP_SYS_ADMIN，所以这次 mount 成功，`/dev/ptmx` 仍指向旧实例，新分配的 pty slave 不出现在 `/dev/pts` 里。`init` 的 `logwrap_fork_execvp`（只有 `linkerconfig` 走它；`exec` 服务不走）在子进程 `open("/dev/pts/N")` 失败后 `_exit(-1)`，父进程 poll 1 秒超时后读到 exit(255)，因此 `linkerconfig` 从未执行，`/linkerconfig/*/ld.config.txt` 一直是 init.rc 写入的 1 字节占位 `#`。

修复（已进 `Dockerfile` patch-stage，也可用 `build/android-16/tools/patch-template-v0.1.2.pl` 从 v0.1.0 或 v0.1.1 模板流式修补）：

1. `/system/etc/init/hw/init.rc`：在文件中**第一个 `on early-init` 块的最开头**（`exec_start apexd-bootstrap` 之前）插入 `umount /dev/ptmx; rm /dev/ptmx; symlink /dev/pts/ptmx /dev/ptmx; chmod 0666 /dev/pts/ptmx`，使 `/dev/ptmx` 与 `/dev/pts` 指向同一个 devpts 实例；对非特权 CT（Android 的 devpts mount 失败）同样安全。v0.1.1 曾追加到 `/init.environ.rc`，但日志显示 `init.rc:15` 的 `on early-init` 先执行，所以该位置无效；v0.1.2 会从 `init.environ.rc` 移除该块。
2. `/system/etc/cgroups.json`：memory controller `MaxActivationDepth` 3 → 0，避免 LXC 已挂 cgroup2 时的 `Device or resource busy` / `Activation of cgroup controller +memory failed`。
3. `/system/etc/init/keystore2.rc`：`rlimit memlock unlimited unlimited` → `8388608 8388608`，匹配 LXC 宿主 8 MiB 的 memlock hard limit。
4. 运行时 `1.2.3`（`deploy/pve-configure-redroid.py`）：特权 CT 渲染 `lxc.mount.auto: proc:rw sys:rw cgroup:rw`；`sys:mixed` 会把 `/sys` 挂成只读，AOSP 16 `apexd` 创建 loop 设备并写 `/sys/block/loopN/queue/read_ahead_kb` 时失败（`Read-only file system`），导致 35 个 APEX 无法激活。非特权 CT 仍保留 `sys:mixed`。更新运行时后对停止的 CT 重新执行 `pve-configure-redroid <VMID> --gpu-mode host --json` 即可生效。

```bash
# 从 v0.1.0 或 v0.1.1 流式生成 v0.1.2 模板（无需解包约 2.6 GiB rootfs）
# 输入文件名按实际模板名替换，例如 redroid16_x86_64_pve_template.tar.zst
zstd -dc redroid16_x86_64_pve_template.tar.zst \
  | perl build/android-16/tools/patch-template-v0.1.2.pl \
  | zstd -T0 -9 -o redroid16_x86_64_pve_template_v0.1.2.tar.zst
```

## 已知边界

- 不含本仓库针对 AOSP 13 编译的 `0007`/`0008`（原生 DHCP）、`0010`/`0011`（蜂窝 RIL）、`0012`/`0013`（虚拟 Wi-Fi）及 `0014`/`0015`（`FLAG_SECURE` 绕过）补丁；DHCP 创建检查会正确拒绝此模板，请使用静态 IPv4。
- 默认 `ro.enable.native.bridge.exec=0` / `exec64=0`，避免容器向宿主共享 `binfmt_misc` 注册 ARM 解释器；ARM APK 内 `.so` 仍正常通过 NativeBridge 运行，仅直接执行独立 ARM CLI 可执行文件不受支持。
- 强反作弊/JNI Hook 加固应用在 x86 翻译层下仍可能闪退。
- 本模板已在构建机完成归档与静态二进制/配置校验，**尚未在真实 PVE 节点完成开机与真机验收**。
