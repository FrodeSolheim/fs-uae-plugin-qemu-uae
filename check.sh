#!/usr/bin/env bash
# Checks that a built plugin runs on other systems than the one it was built on: that it only
# depends on libraries every system of its kind has, and on macOS that it is for the deployment
# target. A configure script turns on what it finds on the build system, so a new dependency shows
# up here rather than on a user's system. The workflow runs it on each plugin it builds.
#
# The same in fs-uae-plugin-qemu-uae, fs-uae-plugin-capsimg and fs-uae-plugin-floppybridge (and
# so are package.sh and macos-sign.sh): what differs is in plugin.env.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=plugin.env
. "${root}/plugin.env"

usage() {
    cat <<EOF
Usage: $0 PLUGIN

PLUGIN is the built plugin, such as
dist/${PLUGIN_NAME}/Libs/x86_64-linux-gnu/${PLUGIN_MODULE}.so.

Environment:
  MACOSX_DEPLOYMENT_TARGET  On macOS, the minimum macOS version the plugin must have (at least
                            11.0 on ARM64). Default: MACOS_DEPLOYMENT_TARGET in plugin.env.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

[[ $# -eq 1 && "$1" != -* ]] || { usage >&2; exit 2; }
plugin="$1"
[[ -f "${plugin}" ]] || die "no such file: ${plugin}"
failed=0

fail() {
    echo "error: $*" >&2
    failed=1
}

check_linux() {
    # The libraries the plugin may link: glibc's and the C++ runtime (the system's, as FS-UAE's
    # Linux dist uses them), and GLib's and zlib's, which every Linux desktop system has and
    # FS-UAE's Linux dist bundles. Those already loaded by FS-UAE are used (one GLib in the
    # process), otherwise the system's. Not GModule, which FS-UAE does not bundle.
    local -a allowed=(libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libgcc_s.so.1
        libstdc++.so.6 libatomic.so.1 ld-linux-x86-64.so.2 ld-linux-aarch64.so.1 libz.so.1
        libglib-2.0.so.0)
    local needed lib
    needed="$(objdump -p "${plugin}" | awk '$1 == "NEEDED" { print $2 }')"
    echo "Libraries:"
    printf '%s\n' "${needed}" | sed 's/^/  /'
    for lib in ${needed}; do
        [[ " ${allowed[*]} " == *" ${lib} "* ]] || fail "links ${lib}, which is not on every system"
    done
    local version
    for version in GLIBC GLIBCXX CXXABI; do
        version="$(objdump -T "${plugin}" | grep -o "${version}_[0-9.]*" | sort -uV | tail -n 1)" ||
            true
        [[ -z "${version}" ]] || echo "Newest ${version%%_*} version needed: ${version#*_}"
    done
    file "${plugin}"
}

check_macos() {
    local target="${MACOSX_DEPLOYMENT_TARGET:-${MACOS_DEPLOYMENT_TARGET}}"
    local libs lib minos archs
    # The libraries (the first line is the file's name, the second its own install name).
    libs="$(otool -L "${plugin}" | tail -n +2 | awk '{ print $1 }')"
    echo "Libraries:"
    printf '%s\n' "${libs}" | sed 's/^/  /'
    for lib in ${libs}; do
        case "${lib}" in
            /usr/lib/*|/System/Library/*) ;;
            # Its own install name (the output name of the build).
            *"${PLUGIN_MODULE}"*) ;;
            *) fail "links ${lib}, which is not part of macOS" ;;
        esac
    done
    # LC_BUILD_VERSION's minos, or for targets before 10.14 LC_VERSION_MIN_MACOSX's version.
    minos="$(otool -l "${plugin}" |
        awk '$1 == "cmd" && $2 ~ /^LC_(BUILD_VERSION|VERSION_MIN_MACOSX)$/ { found = 1 }
             found && ($1 == "minos" || $1 == "version") { print $2; exit }')"
    echo "Minimum macOS version: ${minos:-unknown}"
    archs="$(lipo -archs "${plugin}")"
    echo "Architectures: ${archs}"
    # ARM64 code is for macOS 11.0 or later, whatever the target.
    if [[ "${archs}" == arm64 && "$(printf '%s\n' "${target}" 11.0 | sort -V | head -n 1)" == \
          "${target}" && "${target}" != 11.0 ]]; then
        target=11.0
    fi
    [[ "${minos}" == "${target}" ]] ||
        fail "built for macOS ${minos:-unknown}, not for the deployment target ${target}"
    if codesign --verify --strict "${plugin}" 2> /dev/null; then
        codesign -dv "${plugin}" 2>&1 | grep -E '^(Authority|TeamIdentifier|Timestamp)=' || true
    else
        echo "Not signed"
    fi
}

check_windows() {
    # The DLLs of MSYS2's runtime and libraries, which the plugin must link statically (as the
    # QEMU-UAE builder's own workflow checks).
    local msys2='^(zlib1|lib(glib|gmodule|gobject|gthread|gio|intl|iconv|pcre2|ffi|winpthread|gcc'
    msys2+='|stdc[+][+]|c[+][+]|unwind))[-_.0-9A-Za-z]*\.dll$|^msys-'
    local imports dll
    imports="$(objdump -p "${plugin}" | awk -F': ' '/DLL Name:/ { print $2 }')"
    echo "DLLs:"
    printf '%s\n' "${imports}" | sed 's/^/  /'
    for dll in ${imports}; do
        [[ ! "${dll}" =~ ${msys2} ]] || fail "imports ${dll}, from MSYS2"
    done
    file "${plugin}"
}

case "$(uname -s)" in
    Linux) check_linux ;;
    Darwin) check_macos ;;
    MINGW*|MSYS*|CLANG*|UCRT*) check_windows ;;
    *) die "unsupported operating system: $(uname -s)" ;;
esac

[[ "${failed}" == 0 ]] || die "${plugin} failed the check"
echo "${plugin}: OK"
