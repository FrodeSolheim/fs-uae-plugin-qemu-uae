#!/usr/bin/env bash
# Checks that a built plugin runs on other systems than the one it was built on: that it only
# depends on libraries every system of its kind has, and on macOS that it is for the deployment
# target. QEMU's configure turns on what it finds on the build system, so a new dependency shows up
# here rather than on a user's system. The workflow runs it on each plugin it builds.
set -euo pipefail

usage() {
    cat <<EOF
Usage: $0 PLUGIN

PLUGIN is the built plugin, such as dist/QEMU-UAE/Libs/x86_64-linux-gnu/qemu-uae.so.

Environment:
  MACOSX_DEPLOYMENT_TARGET  On macOS, the minimum macOS version the plugin must have. Default:
                            MACOS_DEPLOYMENT_TARGET in builder.env.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

[[ $# -eq 1 && "$1" != -* ]] || { usage >&2; exit 2; }
plugin="$1"
[[ -f "${plugin}" ]] || die "no such file: ${plugin}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
failed=0

fail() {
    echo "error: $*" >&2
    failed=1
}

check_linux() {
    # The libraries the plugin may link: glibc's, and GLib's and zlib's, which every Linux desktop
    # system has and FS-UAE's Linux dist bundles. Those already loaded by FS-UAE are used (one GLib
    # in the process), otherwise the system's. Not GModule, which FS-UAE does not bundle.
    local -a allowed=(libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libgcc_s.so.1
        libatomic.so.1 ld-linux-x86-64.so.2 ld-linux-aarch64.so.1 libz.so.1 libglib-2.0.so.0)
    local needed lib
    needed="$(objdump -p "${plugin}" | awk '$1 == "NEEDED" { print $2 }')"
    echo "Libraries:"
    printf '%s\n' "${needed}" | sed 's/^/  /'
    for lib in ${needed}; do
        [[ " ${allowed[*]} " == *" ${lib} "* ]] || fail "links ${lib}, which is not on every system"
    done
    echo "Newest glibc version needed: $(objdump -T "${plugin}" |
        grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -n 1)"
    file "${plugin}"
}

check_macos() {
    # shellcheck source=builder.env
    . "${root}/builder.env"
    local target="${MACOSX_DEPLOYMENT_TARGET:-${MACOS_DEPLOYMENT_TARGET}}"
    local libs lib minos
    # The libraries (the first line is the file's name, the second its own install name).
    libs="$(otool -L "${plugin}" | tail -n +2 | awk '{ print $1 }')"
    echo "Libraries:"
    printf '%s\n' "${libs}" | sed 's/^/  /'
    for lib in ${libs}; do
        case "${lib}" in
            /usr/lib/*|/System/Library/*) ;;
            # Its own install name (the builder's output name).
            *qemu-uae*) ;;
            *) fail "links ${lib}, which is not part of macOS" ;;
        esac
    done
    minos="$(otool -l "${plugin}" |
        awk '$1 == "cmd" && $2 == "LC_BUILD_VERSION" { found = 1 }
             found && $1 == "minos" { print $2; exit }')"
    echo "Minimum macOS version: ${minos:-unknown}"
    [[ "${minos}" == "${target}" ]] ||
        fail "built for macOS ${minos:-unknown}, not for the deployment target ${target}"
    echo "Architectures: $(lipo -archs "${plugin}")"
    if codesign --verify --strict "${plugin}" 2> /dev/null; then
        codesign -dv "${plugin}" 2>&1 | grep -E '^(Authority|TeamIdentifier|Timestamp)=' || true
    else
        echo "Not signed"
    fi
}

check_windows() {
    # The DLLs of MSYS2's runtime and libraries (the builder links them statically), as the
    # builder's own workflow checks.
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
