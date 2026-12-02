#!/usr/bin/env bash
# Integrates KernelSU-Next, SUSFS (gki-android14-6.1), and Droidspaces-OSS
# (kABI-safe SYSVIPC patch + defconfig fragments) into a synced AOSP GKI tree.
set -euo pipefail

KERNEL_DIR="${KERNEL_DIR:?KERNEL_DIR must be set (path to synced repo root)}"
REPO_DIR="${REPO_DIR:?REPO_DIR must be set (path to muyu-gki-kernel repo)}"
ENABLE_SUSFS="${ENABLE_SUSFS:-true}"
ENABLE_DROIDSPACES="${ENABLE_DROIDSPACES:-true}"
LOCALVERSION_SUFFIX="${LOCALVERSION_SUFFIX:--muyu}"

COMMON_DIR="$KERNEL_DIR/common"
FRAGMENT="$COMMON_DIR/muyu_defconfig.fragment"

[ -d "$COMMON_DIR/drivers" ] || { echo "ERROR: $COMMON_DIR/drivers not found" >&2; exit 1; }

retry() {
  local n=0
  until [ "$n" -ge 5 ]; do
    "$@" && return 0
    n=$((n + 1))
    echo "[!] retry $n/5 failed for: $*" >&2
    sleep 5
  done
  return 1
}

: > "$FRAGMENT"

echo "=== 1. Integrate KernelSU-Next ==="
if [ "$ENABLE_SUSFS" = "true" ]; then
  KSU_REPO="https://github.com/pershoot/KernelSU-Next.git"
  KSU_BRANCH="dev-susfs"
else
  KSU_REPO="https://github.com/KernelSU-Next/KernelSU-Next.git"
  KSU_BRANCH="dev"
fi

rm -rf "$KERNEL_DIR/KernelSU-Next" "$COMMON_DIR/drivers/kernelsu"
retry git clone --depth=1 -b "$KSU_BRANCH" "$KSU_REPO" "$KERNEL_DIR/KernelSU-Next"

# Wire KernelSU-Next into common/drivers
ln -sf ../../KernelSU-Next/kernel "$COMMON_DIR/drivers/kernelsu"
if ! grep -q 'drivers/kernelsu/Kconfig' "$COMMON_DIR/drivers/Kconfig"; then
  sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' "$COMMON_DIR/drivers/Kconfig"
fi
if ! grep -q 'CONFIG_KSU' "$COMMON_DIR/drivers/Makefile"; then
  echo 'obj-$(CONFIG_KSU) += kernelsu/' >> "$COMMON_DIR/drivers/Makefile"
fi
echo "CONFIG_KSU=y" >> "$FRAGMENT"

if [ "$ENABLE_SUSFS" = "true" ]; then
  echo "=== 2. Apply SUSFS (gki-android14-6.1) ==="
  rm -rf "$KERNEL_DIR/susfs4ksu"
  retry git clone --depth=1 -b gki-android14-6.1 \
    https://gitlab.com/simonpunk/susfs4ksu.git "$KERNEL_DIR/susfs4ksu"

  cp -v "$KERNEL_DIR/susfs4ksu/kernel_patches/fs/"* "$COMMON_DIR/fs/"
  cp -v "$KERNEL_DIR/susfs4ksu/kernel_patches/include/linux/"* "$COMMON_DIR/include/linux/"

  (
    cd "$COMMON_DIR"
    patch -p1 --forward --batch < "$KERNEL_DIR/susfs4ksu/kernel_patches/50_add_susfs_in_gki-android14-6.1.patch"
    if find . -name '*.rej' | grep -q .; then
      echo "ERROR: SUSFS patch produced .rej files:" >&2
      find . -name '*.rej' >&2
      exit 1
    fi
  )

  {
    echo ""
    cat "$REPO_DIR/configs/susfs.fragment"
  } >> "$FRAGMENT"
fi

if [ "$ENABLE_DROIDSPACES" = "true" ]; then
  echo "=== 3. Apply Droidspaces-OSS SYSVIPC kABI Patch & Config ==="
  rm -rf "$KERNEL_DIR/Droidspaces-OSS"
  retry git clone --depth=1 -b main \
    https://github.com/ravindu644/Droidspaces-OSS.git "$KERNEL_DIR/Droidspaces-OSS"

  KABI_PATCH="$KERNEL_DIR/Droidspaces-OSS/Documentation/resources/kernel-patches/GKI/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_6_7_8.patch"
  [ -f "$KABI_PATCH" ] || { echo "ERROR: missing $KABI_PATCH" >&2; exit 1; }

  (
    cd "$COMMON_DIR"
    patch -p1 --forward --batch < "$KABI_PATCH"
    if find . -name '*.rej' | grep -q .; then
      echo "ERROR: Droidspaces kABI patch produced .rej files:" >&2
      find . -name '*.rej' >&2
      exit 1
    fi
  )

  {
    echo ""
    cat "$REPO_DIR/configs/droidspaces.fragment"
  } >> "$FRAGMENT"
fi

echo "=== 4. Clean LOCALVERSION & remove -dirty ==="
{
  echo ""
  echo "# Clean localversion"
  echo "# CONFIG_LOCALVERSION_AUTO is not set"
  if [ -n "$LOCALVERSION_SUFFIX" ]; then
    echo "CONFIG_LOCALVERSION=\"${LOCALVERSION_SUFFIX}\""
  fi
} >> "$FRAGMENT"

# Prevent -dirty suffix from appearing in uname -r
if [ -f "$COMMON_DIR/scripts/setlocalversion" ]; then
  sed -i 's/ -dirty//g' "$COMMON_DIR/scripts/setlocalversion"
fi

echo "=== Final muyu_defconfig.fragment ==="
cat "$FRAGMENT"
