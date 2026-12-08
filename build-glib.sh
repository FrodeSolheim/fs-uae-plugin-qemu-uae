#!/usr/bin/env bash
# Builds GLib as static libraries into a private prefix, for linking into the plugin, so that the
# plugin does not depend on a GLib installed on the user's system. build.sh does this on macOS,
# where the only GLib to link with would otherwise be Homebrew's, which the user may not have and
# which targets the build system's own macOS version. Works on Linux too, for trying it.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [options] PREFIX

Downloads the GLib release builder.env pins (checking its SHA-256) and builds it, with PCRE2,
libffi and proxy-libintl from GLib's Meson subprojects, as static libraries into PREFIX. Then
pkg-config gives the libraries that static linking needs without --static, as QEMU, which
links the plugin as a shared library, asks for them that way. Does nothing when PREFIX already
has this GLib, built by this script for the same macOS deployment target.

Options:
  --work-dir DIR  Download and build directory. Default: PREFIX.build
  -j N, --jobs N  Build jobs. Default: all CPUs.
  -h, --help      Show this help.

Environment:
  MACOSX_DEPLOYMENT_TARGET  On macOS, the oldest macOS version to build for. Default:
                            MACOS_DEPLOYMENT_TARGET in builder.env.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

sha256() {
    (sha256sum "$1" 2> /dev/null || shasum -a 256 "$1") | awk '{ print $1 }'
}

prefix=""
work_dir=""
jobs=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --work-dir)
            [[ $# -ge 2 ]] || die "$1 requires an argument"
            work_dir="$2"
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
        -*)
            die "unknown option: $1"
            ;;
        *)
            [[ -z "${prefix}" ]] || die "only one prefix can be given"
            prefix="$1"
            shift
            ;;
    esac
done
[[ -n "${prefix}" ]] || { usage >&2; exit 2; }

# shellcheck source=builder.env
. "${root}/builder.env"
for var in GLIB_VERSION GLIB_SHA256 MACOS_DEPLOYMENT_TARGET; do
    [[ -n "${!var:-}" ]] || die "${var} is not set in builder.env"
done

for tool in meson ninja pkg-config curl tar; do
    command -v "${tool}" > /dev/null || die "${tool} not found"
done

if [[ "$(uname -s)" == "Darwin" ]]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-${MACOS_DEPLOYMENT_TARGET}}"
fi
if [[ -z "${jobs}" ]]; then
    jobs="$(getconf _NPROCESSORS_ONLN 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null || echo 4)"
fi

mkdir -p "${prefix}"
prefix="$(cd "${prefix}" && pwd)"
work_dir="${work_dir:-${prefix}.build}"
mkdir -p "${work_dir}"
work_dir="$(cd "${work_dir}" && pwd)"

# What the prefix was built from. A prefix with another stamp is built again from scratch.
script_sha256="$(sha256 "${BASH_SOURCE[0]}")"
stamp="glib ${GLIB_VERSION} ${GLIB_SHA256}"
stamp+=" macos ${MACOSX_DEPLOYMENT_TARGET:-none} $(uname -s) $(uname -m) script ${script_sha256}"
stamp_file="${prefix}/build-glib.stamp"
if [[ -f "${stamp_file}" && "$(cat "${stamp_file}")" == "${stamp}" ]]; then
    echo "GLib ${GLIB_VERSION} is already in ${prefix}"
    exit 0
fi

tarball="${work_dir}/glib-${GLIB_VERSION}.tar.xz"
if [[ ! -f "${tarball}" ]]; then
    curl -L --fail -o "${tarball}.tmp" \
        "https://download.gnome.org/sources/glib/${GLIB_VERSION%.*}/glib-${GLIB_VERSION}.tar.xz"
    mv "${tarball}.tmp" "${tarball}"
fi
[[ "$(sha256 "${tarball}")" == "${GLIB_SHA256}" ]] || die "SHA-256 mismatch for ${tarball}"

source_dir="${work_dir}/glib-${GLIB_VERSION}"
build_dir="${work_dir}/glib-build"
rm -rf "${source_dir}" "${build_dir}"
tar -xf "${tarball}" -C "${work_dir}"

# Only what is in the prefix: not Homebrew's or the system's development files, which the plugin
# would then depend on.
rm -rf "${prefix:?}"/*
export PKG_CONFIG_LIBDIR="${prefix}/lib/pkgconfig:${prefix}/share/pkgconfig"
unset PKG_CONFIG_PATH

# PCRE2, libffi and libintl (proxy-libintl) from GLib's subprojects, downloaded by Meson and checked
# against their .wrap files, so that they too are static and in the prefix. iconv and zlib are the
# system's, which every Mac has.
meson setup "${build_dir}" "${source_dir}" \
    --prefix="${prefix}" \
    --libdir=lib \
    --buildtype=release \
    --default-library=static \
    --wrap-mode=default \
    --force-fallback-for=libpcre2-8,libffi,intl \
    -Dtests=false \
    -Dinstalled_tests=false \
    -Dglib_debug=disabled \
    -Dnls=disabled \
    -Dselinux=disabled \
    -Dxattr=false \
    -Dlibmount=disabled \
    -Dlibelf=disabled \
    -Dsysprof=disabled \
    -Dintrospection=disabled \
    -Ddtrace=disabled \
    -Dsystemtap=disabled \
    -Dman-pages=disabled \
    -Ddocumentation=false
meson compile -C "${build_dir}" -j "${jobs}"
meson install -C "${build_dir}"

# QEMU links the plugin as a shared library and asks pkg-config for GLib without --static, which
# leaves out what a static GLib needs (Libs.private and Requires.private). Make those public.
pc_files=()
for dir in "${prefix}/lib/pkgconfig" "${prefix}/share/pkgconfig"; do
    [[ -d "${dir}" ]] && pc_files+=("${dir}"/*.pc)
done
[[ ${#pc_files[@]} -gt 0 ]] || die "no pkg-config files in ${prefix}"
for pc in "${pc_files[@]}"; do
    awk '
        /^Libs:/ { libs = substr($0, 6); next }
        /^Libs\.private:/ { libs_private = substr($0, 14); next }
        /^Requires:/ { requires = substr($0, 10); next }
        /^Requires\.private:/ { requires_private = substr($0, 18); next }
        { print }
        END {
            r = requires
            if (requires_private ~ /[^ ]/) r = (r ~ /[^ ]/ ? r ", " : "") requires_private
            if (r ~ /[^ ]/) print "Requires:" r
            print "Libs:" libs " " libs_private
        }
    ' "${pc}" > "${pc}.tmp"
    mv "${pc}.tmp" "${pc}"
done
find "${prefix}/lib" -maxdepth 1 \( -name '*.dylib' -o -name '*.so' -o -name '*.so.*' \) \
    -print | grep -q . && die "shared libraries in ${prefix}/lib; expected static ones only"

pkg-config --modversion glib-2.0
pkg-config --libs glib-2.0
printf '%s\n' "${stamp}" > "${stamp_file}"
echo "GLib ${GLIB_VERSION} (static) is in ${prefix}"
