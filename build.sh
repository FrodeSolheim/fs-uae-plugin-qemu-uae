#!/usr/bin/env bash
# Builds the plugin for this host and puts it in FS-UAE's plugin layout in the dist directory:
# <dist-dir>/<PLUGIN_NAME>/ with Plugin.ini, ReadMe.txt, Licences/, and the plugin in
# Libs/<triplet>/.
#
# What the plugin is built from, and how, is in build-plugin.sh, which this script sources, and in
# plugin.env. This script is the same in fs-uae-plugin-qemu-uae, fs-uae-plugin-capsimg and
# fs-uae-plugin-floppybridge (as are check.sh, package.sh and macos-sign.sh).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=plugin.env
. "${root}/plugin.env"
# shellcheck source=build-plugin.sh
. "${root}/build-plugin.sh"

usage() {
    cat <<EOF
Usage: $0 [options] [-- arg ...]

Builds ${PLUGIN_MODULE}.so (${PLUGIN_MODULE}.dll on Windows) and writes the plugin to
<dist-dir>/${PLUGIN_NAME}/Libs/<triplet>/. It is built from the commit plugin.env pins of:

  ${PLUGIN_SOURCE}

Arguments after -- go to ${PLUGIN_ARGUMENTS}.

Options:
  --work-dir DIR     Downloads and builds. Default: build
  --dist-dir DIR     Where the plugin folder is written. Default: dist
  --source-dir DIR   Build this checkout of it as it is, instead of the pinned commit.
  -j N, --jobs N     Build jobs. Default: all CPUs.
  -h, --help         Show this help.

Environment:
  STRIP=0            Keep the symbols in the plugin.
  MACOSX_DEPLOYMENT_TARGET
                     The oldest macOS version to build for. Default: MACOS_DEPLOYMENT_TARGET
                     in plugin.env.
$(plugin_usage_environment)
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

# Checks out commit $2 of the git repository $1 in the directory $3, fetching only that commit.
# With more arguments, only those folders of it (such as /external/floppybridge/), fetching only
# their files: a partial clone with a sparse checkout.
fetch_source() {
    local url="$1" commit="$2" dir="$3" head
    shift 3
    local -a filter=()
    if [[ $# -gt 0 ]]; then
        filter=(--filter=blob:none)
    fi
    if [[ ! -d "${dir}/.git" ]]; then
        git init -q "${dir}"
        git -C "${dir}" remote add origin "${url}"
    fi
    git -C "${dir}" remote set-url origin "${url}"
    if [[ $# -gt 0 ]]; then
        git -C "${dir}" sparse-checkout set --no-cone "$@"
    elif [[ "$(git -C "${dir}" config --bool core.sparseCheckout || true)" == "true" ]]; then
        git -C "${dir}" sparse-checkout disable
    fi
    head="$(git -C "${dir}" rev-parse -q --verify HEAD 2>/dev/null || true)"
    if [[ "${head}" != "${commit}" ]]; then
        if ! git -C "${dir}" cat-file -e "${commit}^{commit}" 2>/dev/null; then
            git -C "${dir}" fetch -q --depth 1 ${filter[@]+"${filter[@]}"} origin "${commit}"
        fi
        git -C "${dir}" checkout -q --detach "${commit}"
    fi
    echo "Using ${url} at ${commit}${1:+ (only $*)}"
}

work_dir="${root}/build"
dist_dir="${root}/dist"
source_dir=""
jobs=""
extra_args=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --work-dir|--dist-dir|--source-dir|-j|--jobs)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            case "$1" in
                --work-dir) work_dir="$2" ;;
                --dist-dir) dist_dir="$2" ;;
                --source-dir) source_dir="$2" ;;
                *) jobs="$2" ;;
            esac
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            extra_args=("$@")
            break
            ;;
        *)
            die "unknown option: $1"
            ;;
    esac
done

for var in PLUGIN_NAME PLUGIN_MODULE PACKAGE_REVISION MACOS_DEPLOYMENT_TARGET; do
    [[ -n "${!var:-}" ]] || die "${var} is not set in plugin.env"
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
    plugin_file="${PLUGIN_MODULE}.dll"
else
    plugin_file="${PLUGIN_MODULE}.so"
fi
if [[ "${os}" == "macOS" ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-${MACOS_DEPLOYMENT_TARGET}}"
fi

mkdir -p "${work_dir}"
work_dir="$(cd "${work_dir}" && pwd)"
if [[ -n "${source_dir}" ]]; then
    source_dir="$(cd "${source_dir}" && pwd)"
    echo "Using ${source_dir} as it is" \
        "($(git -C "${source_dir}" rev-parse HEAD 2>/dev/null || echo "not a git checkout"))"
fi

# plugin_build builds the plugin into built_plugin, and sets upstream_version (the version's part
# before fs<revision>) and licence_file.
built_plugin="${work_dir}/${plugin_file}"
upstream_version=""
licence_file=""
rm -f "${built_plugin}"
plugin_build ${extra_args[@]+"${extra_args[@]}"}
[[ -f "${built_plugin}" ]] || die "the build made no ${built_plugin}"
[[ -n "${upstream_version}" && -f "${licence_file}" ]] ||
    die "build-plugin.sh set no upstream_version or licence_file"
version="${upstream_version}fs${PACKAGE_REVISION}"

if [[ "${STRIP:-1}" != "0" ]]; then
    if [[ "${os}" == "macOS" ]]; then
        strip -x "${built_plugin}"
    else
        strip --strip-unneeded "${built_plugin}"
    fi
fi

plugin_dir="${dist_dir}/${PLUGIN_NAME}"
libs_dir="${plugin_dir}/Libs/${triplet}"
rm -rf "${libs_dir}"
mkdir -p "${libs_dir}" "${plugin_dir}/Licences"
cp "${built_plugin}" "${libs_dir}/${plugin_file}"
cp "${licence_file}" "${plugin_dir}/Licences/${PLUGIN_NAME}.txt"
sed "s/^version = .*/version = ${version}/" "${root}/Plugin.ini" > "${plugin_dir}/Plugin.ini"
grep -qx "version = ${version}" "${plugin_dir}/Plugin.ini" || die "Plugin.ini has no version line"
{
    printf '%s\n\n' "${PLUGIN_NAME} ${version}"
    plugin_readme
} > "${plugin_dir}/ReadMe.txt"

echo "${PLUGIN_NAME} ${version} for ${triplet}: ${libs_dir}/${plugin_file}"
