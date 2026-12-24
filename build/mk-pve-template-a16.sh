#!/usr/bin/env bash
# ==============================================================================
# ReDroid 16 (Path B repack/overlay) -> Proxmox VE LXC .tar.zst template builder
#
# Combines:
#   - Base image : docker.io/redroid/redroid:16.0.0-latest (pinned digest)
#   - Compat     : ashmem-memfd, uname (LTS 6.12), selinux_status_updated, iptables-restore shims
#   - Vulkan     : Mesa 26.2.5 (anv + radv, -Dandroid-strict=false) [optional: stock]
#   - ARM trans  : Intel Houdini 14.0.0 (WSABuilds LTS #8, exp 2028-07-01) + libhoudini_a16_shim.so
#   - GApps      : Official Android 16 x86_64 Google SDK Play Store priv-apps & XML configs
#   - Launcher   : Lawnchair 16 Beta 1 (default HOME role; keeps Launcher3QuickStep for Recents)
#   - Browser    : Official Android 16 x86_64 Google Chrome + TrichromeLibrary (default BROWSER role)
#   - Root       : KitsuneMagisk Next (Jordan231111/KitsuneMagisk 31024) via bootanim.rc
#   - Media      : Codec2 enabled (c2.android.opus.encoder in swcodec APEX) + cros gralloc
#
# Proprietary payloads are downloaded into --cache-dir (default: out/cache) at build time
# and are NEVER committed to git.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
A16_DIR="${SCRIPT_DIR}/android-16"

BASE_IMAGE="docker.io/redroid/redroid@sha256:d89f520484bd16aac244e9832a150f72a8b9296f0b4439f3667c8181d1f3b77f"
CACHE_DIR="${REPO_ROOT}/out/cache"
OUTPUT="${REPO_ROOT}/out/redroid16_x86_64_pve_template.tar.zst"
ARM_TRANSLATOR="houdini"
GAPPS="sdk"
LAUNCHER="lawnchair"
BROWSER="chrome"
ROOT_IMPL="kitsune"
VULKAN="mesa"
CODEC2="on"
GRALLOC="cros"
ZSTD_LEVEL=9
KEEP_STAGE=0

# Pinned upstream payloads
WSA_URL="https://github.com/MustardChef/WSABuilds/releases/download/Windows_11_2407.40000.4.0_LTS_8/WSA_2407.40000.4.0_x64_Release-Nightly-NoGApps-NoAmazon.7z"
WSA_SHA256="9c51759762f14cdebde7da08ccf94deb220484215468526e1ef688fd669ab7c1"
WSA_ARCHIVE="WSA_2407.40000.4.0_x64_LTS8_NoGApps_NoAmazon.7z"
WSA_VENDOR_ENTRY="WSA_2407.40000.4.0_x64/vendor.vhdx"

SDK_URL="https://dl.google.com/android/repository/sys-img/google_apis_playstore/x86_64-36_r07.zip"
SDK_SHA1="16fa3c441d29fde6c9eea2f766eecf77032d68b4"
SDK_ARCHIVE="x86_64-36_r07.zip"

LAWNCHAIR_TAG="v16.0.0-beta1.0"
LAWNCHAIR_ARCHIVE="Lawnchair.16.0.0.Beta.1.0.apk"
LAWNCHAIR_URL="https://github.com/LawnchairLauncher/lawnchair/releases/download/${LAWNCHAIR_TAG}/${LAWNCHAIR_ARCHIVE}"
LAWNCHAIR_SHA256="e5c44a649933e3f65da89996885bf81ae084b5c9aa77edd25d436a941653b078"

KITSUNE_TAG="kitsune-canary-5869bd7f9612e1f07e7ec07420afb8f11b868cf6"
KITSUNE_BASE="https://github.com/Jordan231111/KitsuneMagisk/releases/download/${KITSUNE_TAG}"
KITSUNE_APP_SHA256="f44cfa11c5de9a0dabf3dc8a516438ac9eec762a3178ca4a5f4fd772dcb516b7"
KITSUNE_STUB_SHA256="6637139ab1a2e9dd10ec0ea6642e1a2e9edf05c704834b9f4236c699bbd25c32"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --output PATH                 Output .tar.zst template path (default: out/redroid16_x86_64_pve_template.tar.zst)
  --cache-dir PATH              Download/extraction cache directory (default: out/cache)
  --base-image REF              Base Docker image reference (default: pinned redroid:16.0.0-latest digest)
  --arm-translator houdini|none ARM translator overlay (default: houdini)
  --gapps sdk|none              GApps x86_64 overlay (default: sdk)
  --launcher lawnchair|stock    Default HOME launcher overlay (default: lawnchair)
  --browser chrome|stock        Pre-installed default browser overlay (default: chrome)
  --root kitsune|none           Root overlay (default: kitsune)
  --vulkan mesa|stock           Vulkan ICD drivers (default: mesa)
  --no-mesa                     Shorthand for --vulkan stock
  --codec2 on|off               Enable Codec2 / Opus encoder properties (default: on)
  --gralloc cros|gbm            Gralloc backend for host GPU mode (default: cros)
  --zstd-level N                Zstandard compression level 1..19 (default: 9)
  --keep-stage                  Preserve staged payload directory after build
  --help                        Show this help message
EOF
}

while (( $# )); do
    case "$1" in
        --output) OUTPUT="$2"; shift 2 ;;
        --cache-dir) CACHE_DIR="$2"; shift 2 ;;
        --base-image) BASE_IMAGE="$2"; shift 2 ;;
        --arm-translator) ARM_TRANSLATOR="$2"; shift 2 ;;
        --gapps) GAPPS="$2"; shift 2 ;;
        --launcher) LAUNCHER="$2"; shift 2 ;;
        --browser) BROWSER="$2"; shift 2 ;;
        --root) ROOT_IMPL="$2"; shift 2 ;;
        --vulkan) VULKAN="$2"; shift 2 ;;
        --no-mesa) VULKAN="stock"; shift ;;
        --codec2) CODEC2="$2"; shift 2 ;;
        --gralloc) GRALLOC="$2"; shift 2 ;;
        --zstd-level) ZSTD_LEVEL="$2"; shift 2 ;;
        --keep-stage) KEEP_STAGE=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$ARM_TRANSLATOR" in houdini|none) ;; *) echo "Invalid --arm-translator: $ARM_TRANSLATOR" >&2; exit 1 ;; esac
case "$GAPPS" in sdk|none) ;; *) echo "Invalid --gapps: $GAPPS" >&2; exit 1 ;; esac
case "$LAUNCHER" in lawnchair|stock) ;; *) echo "Invalid --launcher: $LAUNCHER" >&2; exit 1 ;; esac
case "$BROWSER" in chrome|stock) ;; *) echo "Invalid --browser: $BROWSER" >&2; exit 1 ;; esac
case "$ROOT_IMPL" in kitsune|none) ;; *) echo "Invalid --root: $ROOT_IMPL" >&2; exit 1 ;; esac
case "$VULKAN" in mesa|stock) ;; *) echo "Invalid --vulkan: $VULKAN" >&2; exit 1 ;; esac
case "$CODEC2" in on|off) ;; *) echo "Invalid --codec2: $CODEC2" >&2; exit 1 ;; esac
case "$GRALLOC" in cros|gbm) ;; *) echo "Invalid --gralloc: $GRALLOC" >&2; exit 1 ;; esac
if ! [[ "$ZSTD_LEVEL" =~ ^[0-9]+$ ]] || (( ZSTD_LEVEL < 1 || ZSTD_LEVEL > 19 )); then
    echo "Invalid --zstd-level: $ZSTD_LEVEL (must be 1..19)" >&2
    exit 1
fi

for cmd in docker curl unzip gzip zstd python3 debugfs 7z fsck.erofs; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Missing required tool: $cmd" >&2; exit 1; }
done

DL_DIR="${CACHE_DIR}/downloads"
STAGE_DIR="${CACHE_DIR}/stage-$$"
OUT_DIR="$(dirname "$OUTPUT")"
mkdir -p "$DL_DIR" "$STAGE_DIR" "$OUT_DIR"

DOCKER_TAG="redroid-pve-a16-build:$$"
EXPORT_CID=""

cleanup() {
    if [ -n "$EXPORT_CID" ]; then
        docker rm -f "$EXPORT_CID" >/dev/null 2>&1 || true
    fi
    docker image rm "$DOCKER_TAG" >/dev/null 2>&1 || true
    if [ "$KEEP_STAGE" = 0 ]; then
        rm -rf "$STAGE_DIR"
    fi
}
trap cleanup EXIT

fetch_verified() {
    local url="$1" dst="$2" algo="$3" expected="$4"
    if [ -f "$dst" ]; then
        if echo "${expected}  ${dst}" | "${algo}sum" -c - >/dev/null 2>&1; then
            echo "[cache] Verified existing ${dst}"
            return 0
        fi
        echo "[cache] Checksum mismatch on ${dst}; re-downloading..."
        rm -f "$dst"
    fi
    echo "[download] ${url}"
    curl -fSL --retry 3 -o "${dst}.part" "$url"
    mv "${dst}.part" "$dst"
    echo "${expected}  ${dst}" | "${algo}sum" -c -
}

stage_houdini() {
    local archive="${DL_DIR}/${WSA_ARCHIVE}"
    fetch_verified "$WSA_URL" "$archive" sha256 "$WSA_SHA256"

    local work="${STAGE_DIR}/_wsa_work"
    local dst="${STAGE_DIR}/houdini/system"
    mkdir -p "$work" "$dst/lib64" "$dst/lib" "$dst/bin" "$dst/etc"

    echo "[houdini] Extracting vendor.vhdx..."
    7z e -y -o"$work" "$archive" "$WSA_VENDOR_ENTRY" >/dev/null
    test -f "$work/vendor.vhdx"
    python3 "${A16_DIR}/tools/vhdx_extract.py" "$work/vendor.vhdx" "$work/vendor.raw"

    echo "[houdini] Extracting Houdini 14 binaries and runtime libs..."
    debugfs -R "dump -p /lib64/libhoudini.so ${dst}/lib64/libhoudini.so" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "dump -p /lib/libhoudini.so ${dst}/lib/libhoudini.so" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "dump -p /bin/houdini64 ${dst}/bin/houdini64" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "dump -p /bin/houdini ${dst}/bin/houdini" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "rdump /lib64/arm64 ${dst}/lib64" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "rdump /lib/arm ${dst}/lib" "$work/vendor.raw" >/dev/null 2>&1
    debugfs -R "rdump /etc/binfmt_misc ${dst}/etc" "$work/vendor.raw" >/dev/null 2>&1

    echo "[houdini] Verifying Houdini 14.0.0_z.GoogleGame_com1.3 signature offsets..."
    python3 - "${dst}/lib64/libhoudini.so" "${dst}/lib/libhoudini.so" <<'PY'
import sys
data64 = open(sys.argv[1], "rb").read()
data32 = open(sys.argv[2], "rb").read()
def cstr(buf, off):
    return buf[off:buf.index(b"\0", off)]
assert cstr(data64, 0x6843a4) == b"/apex/com.android.runtime/bin/linker64", "linker64 string mismatch"
assert cstr(data64, 0x6843cc) == b"__dl__ZL12g_cfi_shadow", "g_cfi_shadow string mismatch"
assert cstr(data64, 0x6843e4) == b"__dl__ZL6solist", "solist string mismatch"
assert data64[0x3057a7:0x3057ac] == bytes([0xe8, 0x94, 0x18, 0x08, 0x00]), "cfi call site mismatch"
assert data64[0x3057c1:0x3057c6] == bytes([0xe8, 0x7a, 0x18, 0x08, 0x00]), "solist call site mismatch"
assert b"14.0.0_z.GoogleGame_com1.3" in data64, "expected WSABuilds LTS #8+ 64-bit Houdini"
assert b"14.0.0_y.GoogleGame_com1.3" in data32, "expected WSABuilds LTS #8+ 32-bit Houdini"
print("[houdini] Verified exact binary signatures (valid through 2028-07-01).")
PY
    test -f "${dst}/lib64/arm64/libc.so"
    test -f "${dst}/lib/arm/libc.so"
    test -f "${dst}/bin/houdini64"
    test -f "${dst}/bin/houdini"
    test -f "${dst}/etc/binfmt_misc/arm64_exe"
    rm -rf "$work"
}

stage_sdk_packages() {
    local archive="${DL_DIR}/${SDK_ARCHIVE}"
    fetch_verified "$SDK_URL" "$archive" sha1 "$SDK_SHA1"

    local work="${STAGE_DIR}/_sdk_work"
    mkdir -p "$work/product_fs"

    echo "[sdk] Extracting product partition from Android 16 Play Store SDK image..."
    unzip -oq "$archive" 'x86_64/system.img' -d "$work"
    python3 "${A16_DIR}/tools/lpunpack.py" "$work/x86_64/system.img" product "$work/product.img"
    if [ "$GAPPS" = sdk ]; then
        python3 "${A16_DIR}/tools/lpunpack.py" "$work/x86_64/system.img" system_ext "$work/system_ext.img"
    fi
    rm -f "$work/x86_64/system.img"

    fsck.erofs --extract="$work/product_fs" "$work/product.img"
    rm -f "$work/product.img"

    if [ "$GAPPS" = sdk ]; then
        local dst="${STAGE_DIR}/gapps/system"
        mkdir -p "$work/system_ext_fs" \
            "$dst/product/etc/permissions" "$dst/product/etc/sysconfig" "$dst/product/etc/default-permissions" \
            "$dst/system_ext/etc/permissions"
        fsck.erofs --extract="$work/system_ext_fs" "$work/system_ext.img"
        rm -f "$work/system_ext.img"

        for app in PrebuiltGmsCore Phonesky GoogleOneTimeInitializer PartnerSetupPrebuilt ConfigUpdater; do
            mkdir -p "${dst}/product/priv-app/${app}"
            cp "${work}/product_fs/priv-app/${app}/${app}.apk" "${dst}/product/priv-app/${app}/${app}.apk"
        done
        for app in GoogleServicesFramework GoogleFeedback; do
            mkdir -p "${dst}/system_ext/priv-app/${app}"
            cp "${work}/system_ext_fs/priv-app/${app}/${app}.apk" "${dst}/system_ext/priv-app/${app}/${app}.apk"
        done

        for f in privapp-permissions-google-p.xml privapp-permissions-sdk-google.xml split-permissions-google.xml; do
            cp "${work}/product_fs/etc/permissions/${f}" "${dst}/product/etc/permissions/${f}"
        done
        for f in google.xml google_build.xml google-hiddenapi-package-whitelist.xml google-staged-installer-whitelist.xml disable-zero-touch.xml; do
            cp "${work}/product_fs/etc/sysconfig/${f}" "${dst}/product/etc/sysconfig/${f}"
        done
        for f in default-permissions.xml default-permissions-sdk-google.xml; do
            cp "${work}/product_fs/etc/default-permissions/${f}" "${dst}/product/etc/default-permissions/${f}"
        done
        cp "${work}/system_ext_fs/etc/permissions/privapp-permissions-google-se.xml" "${dst}/system_ext/etc/permissions/privapp-permissions-google-se.xml"

        echo "[gapps] Staged 7 native x86_64 API 36 Google priv-apps and 11 XML configs."
    fi

    if [ "$BROWSER" = chrome ]; then
        local cdst="${STAGE_DIR}/chrome/system/product/app"
        mkdir -p "${cdst}/Chrome" "${cdst}/TrichromeLibrary"
        gzip -dc "${work}/product_fs/app/Chrome/Chrome.apk.gz" > "${cdst}/Chrome/Chrome.apk"
        gzip -dc "${work}/product_fs/app/TrichromeLibrary/TrichromeLibrary.apk.gz" > "${cdst}/TrichromeLibrary/TrichromeLibrary.apk"
        test -s "${cdst}/Chrome/Chrome.apk"
        test -s "${cdst}/TrichromeLibrary/TrichromeLibrary.apk"
        echo "[chrome] Staged official Android 16 x86_64 Chrome + TrichromeLibrary APKs."
    fi

    rm -rf "$work"
}

stage_launcher() {
    local archive="${DL_DIR}/${LAWNCHAIR_ARCHIVE}"
    fetch_verified "$LAWNCHAIR_URL" "$archive" sha256 "$LAWNCHAIR_SHA256"

    local dst="${STAGE_DIR}/launcher/system/product/app/Lawnchair"
    mkdir -p "$dst"
    cp "$archive" "${dst}/Lawnchair.apk"
    test -s "${dst}/Lawnchair.apk"
    echo "[launcher] Staged Lawnchair ${LAWNCHAIR_TAG} APK."
}

stage_kitsune() {
    local kdir="${DL_DIR}/kitsune-31024"
    mkdir -p "$kdir"
    fetch_verified "${KITSUNE_BASE}/app-release.apk" "${kdir}/app-release.apk" sha256 "$KITSUNE_APP_SHA256"
    fetch_verified "${KITSUNE_BASE}/stub-release.apk" "${kdir}/stub-release.apk" sha256 "$KITSUNE_STUB_SHA256"

    local work="${STAGE_DIR}/_kitsune_work"
    local dst="${STAGE_DIR}/kitsune/system/etc/init/magisk"
    mkdir -p "$work" "$dst"
    unzip -oq "${kdir}/app-release.apk" 'lib/x86_64/*' 'lib/x86/libmagisk.so' 'assets/*' -d "$work"

    for pair in \
        "libmagisk.so:magisk" \
        "libmagiskinit.so:magiskinit" \
        "libmagiskpolicy.so:magiskpolicy" \
        "libmagiskboot.so:magiskboot" \
        "libbusybox.so:busybox" \
        "libinit-ld.so:init-ld" \
        "libbootctl.so:bootctl"; do
        src="${pair%%:*}"
        out="${pair##*:}"
        cp "${work}/lib/x86_64/${src}" "${dst}/${out}"
        chmod 755 "${dst}/${out}"
    done
    cp "${work}/lib/x86/libmagisk.so" "${dst}/magisk32"
    chmod 755 "${dst}/magisk32"

    for f in "${work}/assets/"*.sh; do
        cp "$f" "${dst}/$(basename "$f")"
    done
    cp "${kdir}/stub-release.apk" "${dst}/stub.apk"
    cp "${kdir}/app-release.apk" "${dst}/kitsune.apk"
    cp "${A16_DIR}/rc/kitsune-boot.sh" "${dst}/kitsune-boot.sh"
    chmod 755 "${dst}/kitsune-boot.sh"

    echo "[kitsune] Staged KitsuneMagisk Next 31024 payload."
    rm -rf "$work"
}

echo "============================================================"
echo " ReDroid 16 Path B -> Proxmox VE LXC template build"
echo " Base image     : ${BASE_IMAGE}"
echo " Output         : ${OUTPUT}"
echo " Cache dir      : ${CACHE_DIR}"
echo " ARM translator : ${ARM_TRANSLATOR}"
echo " GApps          : ${GAPPS}"
echo " Launcher       : ${LAUNCHER}"
echo " Browser        : ${BROWSER}"
echo " Root           : ${ROOT_IMPL}"
echo " Vulkan         : ${VULKAN}"
echo " Codec2 / Opus  : ${CODEC2}"
echo " Gralloc (host) : ${GRALLOC}"
echo "============================================================"

mkdir -p "${STAGE_DIR}/houdini" "${STAGE_DIR}/gapps" "${STAGE_DIR}/chrome" "${STAGE_DIR}/launcher" "${STAGE_DIR}/kitsune"
if [ "$ARM_TRANSLATOR" = houdini ]; then stage_houdini; fi
if [ "$GAPPS" = sdk ] || [ "$BROWSER" = chrome ]; then stage_sdk_packages; fi
if [ "$LAUNCHER" = lawnchair ]; then stage_launcher; fi
if [ "$ROOT_IMPL" = kitsune ]; then stage_kitsune; fi

echo "[docker] Building assembled rootfs image (${DOCKER_TAG})..."
docker buildx build --load \
    -f "${A16_DIR}/Dockerfile" \
    --build-arg "BASE_IMAGE=${BASE_IMAGE}" \
    --build-arg "VULKAN=${VULKAN}" \
    --build-arg "ARM_TRANSLATOR=${ARM_TRANSLATOR}" \
    --build-arg "GAPPS=${GAPPS}" \
    --build-arg "LAUNCHER=${LAUNCHER}" \
    --build-arg "BROWSER=${BROWSER}" \
    --build-arg "ROOT_IMPL=${ROOT_IMPL}" \
    --build-arg "CODEC2=${CODEC2}" \
    --build-arg "GRALLOC=${GRALLOC}" \
    --build-context "payloads=${STAGE_DIR}" \
    -t "${DOCKER_TAG}" \
    "${A16_DIR}"

echo "[export] Exporting rootfs and compressing with zstd -T0 -${ZSTD_LEVEL} -> ${OUTPUT}"
EXPORT_CID="$(docker create "${DOCKER_TAG}")"
TMP_OUT="${OUTPUT}.part"
rm -f "$TMP_OUT"
docker export "$EXPORT_CID" | zstd -T0 "-${ZSTD_LEVEL}" -f -o "$TMP_OUT"
mv "$TMP_OUT" "$OUTPUT"
docker rm -f "$EXPORT_CID" >/dev/null 2>&1 || true
EXPORT_CID=""

SHA256_VAL="$(sha256sum "$OUTPUT" | awk '{print $1}')"
SIZE_BYTES="$(stat -c %s "$OUTPUT")"
printf '%s  %s\n' "$SHA256_VAL" "$(basename "$OUTPUT")" > "${OUTPUT}.sha256"

python3 - "$OUTPUT" "$BASE_IMAGE" "$ARM_TRANSLATOR" "$GAPPS" "$LAUNCHER" "$BROWSER" "$ROOT_IMPL" "$VULKAN" "$CODEC2" "$GRALLOC" "$SHA256_VAL" "$SIZE_BYTES" "$WSA_SHA256" "$SDK_SHA1" "$LAWNCHAIR_TAG" "$LAWNCHAIR_SHA256" "$KITSUNE_TAG" "$KITSUNE_APP_SHA256" <<'PY'
import datetime, json, pathlib, sys
out = pathlib.Path(sys.argv[1])
manifest = {
    "artifact": out.name,
    "sha256": sys.argv[11],
    "size_bytes": int(sys.argv[12]),
    "built_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "base_image": sys.argv[2],
    "options": {
        "arm_translator": sys.argv[3],
        "gapps": sys.argv[4],
        "launcher": sys.argv[5],
        "browser": sys.argv[6],
        "root": sys.argv[7],
        "vulkan": sys.argv[8],
        "codec2": sys.argv[9],
        "gralloc": sys.argv[10],
    },
    "pins": {
        "wsabuilds_lts8_sha256": sys.argv[13] if sys.argv[3] == "houdini" else None,
        "sdk_x86_64_36_r07_sha1": sys.argv[14] if (sys.argv[4] == "sdk" or sys.argv[6] == "chrome") else None,
        "lawnchair_tag": sys.argv[15] if sys.argv[5] == "lawnchair" else None,
        "lawnchair_sha256": sys.argv[16] if sys.argv[5] == "lawnchair" else None,
        "kitsune_release_tag": sys.argv[17] if sys.argv[7] == "kitsune" else None,
        "kitsune_app_sha256": sys.argv[18] if sys.argv[7] == "kitsune" else None,
    },
}
out.with_suffix(out.suffix + ".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
PY

echo "============================================================"
echo " DONE: ${OUTPUT}"
echo " Size  : ${SIZE_BYTES} bytes"
echo " SHA256: ${SHA256_VAL}"
echo "============================================================"
