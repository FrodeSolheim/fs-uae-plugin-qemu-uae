#!/usr/bin/env bash
# Builds the QEMU-UAE plugin for this host with the builder pinned in builder.env, and puts it in
# FS-UAE's plugin layout in the dist directory.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [options] [-- configure-arg ...]

Builds qemu-uae.so (qemu-uae.dll on Windows) with the QEMU-UAE builder at the commit
builder.env pins, and writes the plugin to <dist-dir>/QEMU-UAE/Libs/<triplet>/.
Arguments after -- go to QEMU's configure, through the builder.

Options:
  --work-dir DIR     Builder checkout, QEMU download and build. Default: build
  --dist-dir DIR     Where the plugin folder is written. Default: dist
  --builder-dir DIR  Use this builder checkout as it is, instead of the pinned commit.
  -j N, --jobs N     Build jobs. Default: the builder's (all CPUs).
  -h, --help         Show this help.

Environment:
  STRIP=0            Keep the symbols in the plugin.
  MACOSX_DEPLOYMENT_TARGET
                     The oldest macOS version to build for. Default: MACOS_DEPLOYMENT_TARGET
                     in builder.env.
  QEMU_UAE_DEPS_PREFIX
                     The prefix with GLib to build with. Default on macOS: <work-dir>/glib,
                     made by build-glib.sh; elsewhere the system's GLib.
  The builder's other variables (in its --help) are passed on.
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
for var in BUILDER_URL BUILDER_COMMIT QEMU_VERSION PACKAGE_REVISION MACOS_DEPLOYMENT_TARGET; do
    [[ -n "${!var:-}" ]] || die "${var} is not set in builder.env"
done

case "$(uname -s)" in
    Linux) os=Linux ;;
    Darwin) os=macOS ;;
    MINGW*|MSYS*|CLANG*|UCRT*) os=Windows ;;
    *) die "unsupported operating system: $(uname -s)" ;;
esac
machine="${MSYSTEM_CARCH:-$(uname -m)}"
case "${machine}" in
    x86_64|amd64) cpu=x86_64 ;;
    aarch64|arm64) cpu=aarch64 ;;
    *) die "unsupported architecture: ${machine}" ;;
esac
# The plugin goes in Libs/<triplet>/, with the triplet FS-UAE's dists name the platform by
# (HOST_TRIPLET in FS-UAE's configure.ac).
case "${os}" in
    Linux) triplet="${cpu}-linux-gnu" ;;
    Windows) triplet="${cpu}-w64-mingw32" ;;
    macOS) triplet="${cpu/aarch64/arm64}-apple-darwin" ;;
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
    commit="$(git -C "${builder_dir}" rev-parse HEAD 2>/dev/null || echo "not a git checkout")"
    echo "Using the builder in ${builder_dir} as it is (${commit})"
else
    builder_dir="${work_dir}/uae-ppc-plugin"
    if [[ ! -d "${builder_dir}/.git" ]]; then
        git init -q "${builder_dir}"
        git -C "${builder_dir}" remote add origin "${BUILDER_URL}"
    fi
    git -C "${builder_dir}" remote set-url origin "${BUILDER_URL}"
    commit="$(git -C "${builder_dir}" rev-parse -q --verify HEAD 2>/dev/null || true)"
    if [[ "${commit}" != "${BUILDER_COMMIT}" ]]; then
        if ! git -C "${builder_dir}" cat-file -e "${BUILDER_COMMIT}^{commit}" 2>/dev/null; then
            git -C "${builder_dir}" fetch -q --depth 1 origin "${BUILDER_COMMIT}"
        fi
        git -C "${builder_dir}" checkout -q --detach "${BUILDER_COMMIT}"
    fi
    echo "Using the builder ${BUILDER_URL} at ${BUILDER_COMMIT}"
fi

# On macOS, GLib is linked statically from a prefix of its own (build-glib.sh), built for the
# deployment target, unless QEMU_UAE_DEPS_PREFIX names another prefix: the only other GLib there is
# Homebrew's, which users may not have, and which targets the build system's macOS version.
if [[ "${os}" == "macOS" ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-${MACOS_DEPLOYMENT_TARGET}}"
    if [[ -z "${QEMU_UAE_DEPS_PREFIX:-}" ]]; then
        export QEMU_UAE_DEPS_PREFIX="${work_dir}/glib"
        "${root}/build-glib.sh" ${jobs:+--jobs "${jobs}"} "${QEMU_UAE_DEPS_PREFIX}"
    fi
fi

# Features the builder's configure-qemu-uae leaves on, which the plugin has no use for and which
# would add dependencies. REVIEW: send these upstream to configure-qemu-uae.
#
# TCG plugins (QEMU's own instrumentation plugins, loaded with -plugin) are on by default except in
# static builds, and link GModule, which FS-UAE does not bundle on Linux.
configure_args=(--disable-plugins)
# QEMU's configure enables what it finds on the build system, even with no audio drivers, so the
# plugin would need those libraries on the user's system too.
if [[ "${os}" == "Linux" ]]; then
    configure_args+=(--disable-alsa --disable-pa --disable-sndio --disable-pipewire --disable-jack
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

# The plugin ABI version the plugin reports (qemu_uae_version), the package version's first part.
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
libs_dir="${plugin_dir}/Libs/${triplet}"
rm -rf "${libs_dir}"
mkdir -p "${libs_dir}" "${plugin_dir}/Licences"
cp "${built_plugin}" "${libs_dir}/${plugin_file}"
cp "${source_dir}/COPYING" "${plugin_dir}/Licences/QEMU-UAE.txt"
sed "s/^version = .*/version = ${version}/" "${root}/Plugin.ini" > "${plugin_dir}/Plugin.ini"
grep -qx "version = ${version}" "${plugin_dir}/Plugin.ini" || die "Plugin.ini has no version line"
cat > "${plugin_dir}/ReadMe.txt" <<EOF
QEMU-UAE ${version}

The QEMU-UAE plugin gives FS-UAE PowerPC CPU emulation, for PPC accelerator boards such
as CyberStorm PPC and Blizzard PPC. Extract this folder into FS-UAE's Plugins folder.

It is QEMU ${QEMU_VERSION} with the QEMU-UAE patch deck, built by
https://github.com/FrodeSolheim/fs-uae-plugin-qemu-uae from:

- https://download.qemu.org/qemu-${QEMU_VERSION}.tar.xz
- ${BUILDER_URL%.git} at commit ${BUILDER_COMMIT}

QEMU-UAE is licensed under the GNU General Public License, version 2 (Licences/QEMU-UAE.txt).
EOF

echo "QEMU-UAE ${version} for ${triplet}: ${libs_dir}/${plugin_file}"
