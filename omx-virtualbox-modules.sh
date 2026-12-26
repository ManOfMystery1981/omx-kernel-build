#!/usr/bin/env bash
# omx-virtualbox-modules.sh
# Build, install, and load VirtualBox kernel modules for a custom
# Clang/LLVM-built XanMod kernel on OpenMandriva ROME.
#
# Why this exists: VirtualBox modules shipped for the stock kernel do not
# load on a custom kernel, and building them against a Clang/ThinLTO kernel
# tree hits several traps, all handled below:
#   1. /lib/modules/<kver>/build is a relative symlink that breaks through
#      the /lib -> /usr/lib merged-usr symlink. Repointed absolute.
#   2. Native-CPU tuning can drop CONFIG_X86_L1_CACHE_SHIFT from the devel
#      tree config, breaking module compiles. Restored (=6, 64-byte line).
#   3. The kernel is Clang-built; gcc chokes on its flags. LLVM=1 required.
#   4. VirtualBox sources need their own dir on the include path and
#      -Wno-error=unknown-warning-option (GCC diagnostic pragmas).
#   5. vboxnetflt/vboxnetadp modpost needs vboxdrv's Module.symvers via an
#      absolute KBUILD_EXTRA_SYMBOLS path.
#
# Usage: sudo ./omx-virtualbox-modules.sh [kernel-version]
# Default kernel version: running kernel (uname -r).
set -euo pipefail

KVER="${1:-$(uname -r)}"
KBUILD="/lib/modules/${KVER}/build"
KSRC="/usr/src/kernels/${KVER}"

if [[ $EUID -ne 0 ]]; then
    echo "Run as root: sudo $0 ${KVER}" >&2
    exit 1
fi

# Locate VirtualBox module sources (kernel-module-sources package).
VBOX_SRC=""
for d in /usr/src/virtualbox-*; do
    [[ -d "$d/vboxdrv" ]] && VBOX_SRC="$d"
done
if [[ -z "$VBOX_SRC" ]]; then
    echo "No VirtualBox sources in /usr/src/virtualbox-*." >&2
    echo "Install them first, e.g.: sudo dnf install virtualbox-kernel-module-sources" >&2
    exit 1
fi
echo "Kernel:  ${KVER}"
echo "Sources: ${VBOX_SRC}"

if [[ ! -d "$KSRC" ]]; then
    echo "Kernel devel tree ${KSRC} not found." >&2
    echo "Install the matching kernel devel RPM first." >&2
    exit 1
fi

# 1. Absolute build/source symlinks (relative ones break via /lib->/usr/lib).
ln -sfn "$KSRC" "/lib/modules/${KVER}/build"
ln -sfn "$KSRC" "/lib/modules/${KVER}/source"

# 2. Restore CONFIG_X86_L1_CACHE_SHIFT if native tuning dropped it.
if ! grep -q '^CONFIG_X86_L1_CACHE_SHIFT=' "${KSRC}/.config"; then
    echo 'CONFIG_X86_L1_CACHE_SHIFT=6' >> "${KSRC}/.config"
    echo '#define CONFIG_X86_L1_CACHE_SHIFT 6' >> "${KSRC}/include/generated/autoconf.h"
    echo "Restored CONFIG_X86_L1_CACHE_SHIFT=6 in devel tree."
fi

build_module() {
    local mod="$1"
    local extra=()
    if [[ "$mod" != "vboxdrv" ]]; then
        extra=(KBUILD_EXTRA_SYMBOLS="${VBOX_SRC}/vboxdrv/Module.symvers")
    fi
    echo "Building ${mod}..."
    env LLVM=1 "${extra[@]}" \
        EXTRA_CFLAGS="-I${VBOX_SRC}/${mod} -Wno-error=unknown-warning-option" \
        make -C "${VBOX_SRC}/${mod}" KERN_DIR="$KBUILD" > "/tmp/${mod}.log" 2>&1 || {
            echo "${mod} build failed; last lines of /tmp/${mod}.log:" >&2
            tail -15 "/tmp/${mod}.log" >&2
            exit 1
        }
}

build_module vboxdrv
build_module vboxnetflt
build_module vboxnetadp

# Install and load.
install -Dm644 \
    "${VBOX_SRC}/vboxdrv/vboxdrv.ko" \
    "${VBOX_SRC}/vboxnetflt/vboxnetflt.ko" \
    "${VBOX_SRC}/vboxnetadp/vboxnetadp.ko" \
    -t "/lib/modules/${KVER}/misc/"
depmod -a "$KVER"

# Persist across reboots.
printf 'vboxdrv\nvboxnetflt\nvboxnetadp\n' > /etc/modules-load.d/virtualbox.conf

if [[ "$KVER" == "$(uname -r)" ]]; then
    modprobe vboxdrv
    modprobe vboxnetflt
    modprobe vboxnetadp
    lsmod | grep vbox
    echo "VirtualBox modules built, installed, and loaded for ${KVER}."
else
    echo "VirtualBox modules built and installed for ${KVER} (not running; load on next boot)."
fi
