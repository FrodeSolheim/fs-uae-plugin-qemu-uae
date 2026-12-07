#!/usr/bin/env bash
# Builds the QEMU-UAE plugin for this host with the builder pinned in builder.env, and puts it in
# FS-UAE's plugin layout in the dist directory.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [options] [-- configure-arg ...]

Builds qemu-uae.so (qemu-uae.dll on Windows) with the QEMU-UAE builder at the commit
builder.env pins, and writes the plugin to <dist-dir>/QEMU-UAE/<OS>/<arch>/.
Arguments after -- go to QEMU's configure, through the builder.

Options:
  --work-dir DIR     Builder checkout, QEMU download and build. Default: build
  --dist-dir DIR     Where the plugin folder is written. Default: dist
  --builder-dir DIR  Use this builder checkout as it is, instead of the pinned commit.
  -j N, --jobs N     Build jobs. Default: the builder's (all CPUs).
  -h, --help         Show this help.

Environment:
  STRIP=0            Keep the symbols in the plugin.
  The builder's own variables (QEMU_UAE_DEPS_PREFIX, MACOSX_DEPLOYMENT_TARGET and the
  others in its --help) are passed on.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

work_dir="${root}/build"
dist_dir="${root}/dist"
builder_dir=""
jobs=""
builder_args=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --work-dir)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            work_dir="$2"
            shift 2
            ;;
        --dist-dir)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            dist_dir="$2"
            shift 2
            ;;
        --builder-dir)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            builder_dir="$2"
            shift 2
            ;;
        -j|--jobs)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            jobs="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            builder_args=("$@")
            break
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

# shellcheck source=builder.env
. "${root}/builder.env"
for var in BUILDER_URL BUILDER_COMMIT QEMU_VERSION PACKAGE_REVISION; do
    [[ -n "${!var:-}" ]] || die "${var} is not set in builder.env"
done

# FS-UAE's names for the operating system and architecture (OS_NAME_3 in configure.ac, ARCH_NAME
# in od-fs/fsuae/fsuae-plugins.cpp).
case "$(uname -s)" in
    Linux) os=Linux ;;
    Darwin) os=macOS ;;
    MINGW*|MSYS*|CLANG*|UCRT*) os=Windows ;;
    *) die "unsupported operating system: $(uname -s)" ;;
esac
machine="${MSYSTEM_CARCH:-$(uname -m)}"
case "${machine}" in
    x86_64|amd64) arch=x86-64 ;;
    aarch64|arm64) arch=ARM64 ;;
    *) die "unsupported architecture: ${machine}" ;;
esac
if [[ "${os}" == "Windows" ]]; then
    plugin_file=qemu-uae.dll
else
    plugin_file=qemu-uae.so
fi

mkdir -p "${work_dir}"
work_dir="$(cd "${work_dir}" && pwd)"

if [[ -n "${builder_dir}" ]]; then
    builder_dir="$(cd "${builder_dir}" && pwd)"
    echo "Using the builder in ${builder_dir} as it is ($(git -C "${builder_dir}" rev-parse HEAD 2>/dev/null || echo "not a git checkout"))"
else
    builder_dir="${work_dir}/uae-ppc-plugin"
    if [[ ! -d "${builder_dir}/.git" ]]; then
        git init -q "${builder_dir}"
        git -C "${builder_dir}" remote add origin "${BUILDER_URL}"
    fi
    git -C "${builder_dir}" remote set-url origin "${BUILDER_URL}"
    if [[ "$(git -C "${builder_dir}" rev-parse -q --verify HEAD 2>/dev/null)" != "${BUILDER_COMMIT}" ]]; then
        if ! git -C "${builder_dir}" cat-file -e "${BUILDER_COMMIT}^{commit}" 2>/dev/null; then
            git -C "${builder_dir}" fetch -q --depth 1 origin "${BUILDER_COMMIT}"
        fi
        git -C "${builder_dir}" checkout -q --detach "${BUILDER_COMMIT}"
    fi
    echo "Using the builder ${BUILDER_URL} at ${BUILDER_COMMIT}"
fi

# QEMU's configure enables what it finds on the build system, even with no audio drivers, so the
# plugin would need those libraries on the user's system too. Turn off the optional ones the
# builder's configure-qemu-uae leaves on. REVIEW: send these upstream to configure-qemu-uae.
configure_args=()
if [[ "${os}" == "Linux" ]]; then
    configure_args=(--disable-alsa --disable-pa --disable-sndio --disable-pipewire --disable-jack
                    --disable-oss --disable-libudev --disable-selinux --disable-xkbcommon
                    --disable-libkeyutils --disable-libdw --disable-valgrind --disable-u2f
                    --disable-linux-io-uring --disable-blkio --disable-mpath --disable-af-xdp
                    --disable-gio)
fi

qemu_work_dir="${work_dir}/qemu"
built_plugin="${work_dir}/${plugin_file}"
QEMU_UAE_QEMU_VERSION="${QEMU_VERSION}" "${builder_dir}/build-qemu-uae-plugin.sh" \
    --clean --work-dir "${qemu_work_dir}" --output "${built_plugin}" \
    ${jobs:+--jobs "${jobs}"} -- ${configure_args[@]+"${configure_args[@]}"} \
    ${builder_args[@]+"${builder_args[@]}"}

source_dir="${qemu_work_dir}/qemu-${QEMU_VERSION}-uae"

# The plugin ABI version the plugin reports (qemu_uae_version), the first part of the package version.
abi_version="$(awk '
    $1 == "#define" && $2 == "VERSION_MAJOR" { major = $3 }
    $1 == "#define" && $2 == "VERSION_MINOR" { minor = $3 }
    $1 == "#define" && $2 == "VERSION_REVISION" { revision = $3 }
    END { print major "." minor "." revision }
' "${source_dir}/uae/qemu-uae-main.c")"
[[ "${abi_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    die "could not read the plugin version from uae/qemu-uae-main.c (got ${abi_version})"
version="${abi_version}qemu${QEMU_VERSION}fs${PACKAGE_REVISION}"

if [[ "${STRIP:-1}" != "0" ]]; then
    if [[ "${os}" == "macOS" ]]; then
        strip -x "${built_plugin}"
    else
        strip --strip-unneeded "${built_plugin}"
    fi
fi

plugin_dir="${dist_dir}/QEMU-UAE"
arch_dir="${plugin_dir}/${os}/${arch}"
rm -rf "${arch_dir}"
mkdir -p "${arch_dir}" "${plugin_dir}/Licenses"
cp "${built_plugin}" "${arch_dir}/${plugin_file}"
cp "${source_dir}/COPYING" "${plugin_dir}/Licenses/QEMU-UAE.txt"
sed "s/^version = .*/version = ${version}/" "${root}/Plugin.ini" > "${plugin_dir}/Plugin.ini"
grep -qx "version = ${version}" "${plugin_dir}/Plugin.ini" || die "Plugin.ini has no version line"
printf '%s\n' "${version}" > "${plugin_dir}/Version.txt"
printf '%s\n' "${version}" > "${arch_dir}/Version.txt"
cat > "${plugin_dir}/ReadMe.txt" <<EOF
QEMU-UAE ${version}

The QEMU-UAE plugin gives FS-UAE PowerPC CPU emulation, for PPC accelerator boards such
as CyberStorm PPC and Blizzard PPC. Extract this folder into FS-UAE's Plugins folder.

It is QEMU ${QEMU_VERSION} with the QEMU-UAE patch deck, built by
https://github.com/FrodeSolheim/fs-uae-plugin-qemu-uae from:

- https://download.qemu.org/qemu-${QEMU_VERSION}.tar.xz
- ${BUILDER_URL%.git} at commit ${BUILDER_COMMIT}

QEMU-UAE is licensed under the GNU General Public License, version 2 (Licenses/QEMU-UAE.txt).
EOF

echo "QEMU-UAE ${version} for ${os} ${arch}: ${arch_dir}/${plugin_file}"
