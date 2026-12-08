#!/usr/bin/env bash
# Makes the plugin's archives: one per platform from the dist directory build.sh writes, and the
# bundle with every platform, merged from those. The workflow (.github/workflows/build.yml) makes an
# archive in each build job and the bundle in its bundle job.
#
# The same in fs-uae-plugin-qemu-uae, fs-uae-plugin-capsimg and fs-uae-plugin-floppybridge (and
# so are check.sh and macos-sign.sh): what differs is in plugin.env.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=plugin.env
. "${root}/plugin.env"

usage() {
    cat <<EOF
Usage: $0 archive [--dist-dir DIR] OUT_DIR
       $0 bundle [--expect PLATFORM]... OUT_DIR ARCHIVE...

archive: puts the ${PLUGIN_NAME} folder of the dist directory (default: dist) in a zip archive in
OUT_DIR, ${PLUGIN_NAME}_<version>_<triplet>.zip (underscores between the parts, since the
triplet has hyphens) when it has one platform, otherwise ${PLUGIN_NAME}_<version>.zip, and
prints the archive's path.

bundle: merges the ${PLUGIN_NAME} folders of the archives into OUT_DIR/${PLUGIN_NAME}, checking that
they have the same version and the same files besides their platforms' (Libs/<triplet>/), and
that no platform comes twice, and puts it in the archive OUT_DIR/${PLUGIN_NAME}_<version>.zip. With
--expect (such as --expect x86_64-linux-gnu), fails when that platform is not there. Prints
the archive's path.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

# The platforms (triplets) in a plugin folder: the folders in Libs with a plugin in them.
platforms() {
    [[ -d "$1/Libs" ]] || return 0
    (cd "$1/Libs" && find . -mindepth 2 -maxdepth 2 -type f \
        \( -name "${PLUGIN_MODULE}.so" -o -name "${PLUGIN_MODULE}.dll" \) |
        sed 's|^\./||; s|/[^/]*$||' | sort)
}

# Reads the platforms of the plugin folder $1 into the array found (bash 3.2 has no mapfile).
read_platforms() {
    found=()
    local line
    while IFS= read -r line; do
        found+=("${line}")
    done < <(platforms "$1")
}

# The version in the Plugin.ini of the plugin folder $1: <upstream version>[<more>]fs<revision>,
# such as 3.8.2qemu11.1.4fs1, 5.1fs3 or 1.6.4fs1.
version_of() {
    local version
    [[ -f "$1/Plugin.ini" ]] || die "no Plugin.ini in $1"
    version="$(sed -n 's/^version *= *//p' "$1/Plugin.ini" | tr -d '\r')"
    [[ "${version}" =~ ^[0-9]+(\.[0-9]+)+([a-z]+[0-9][-.0-9a-z]*)?fs[0-9]+$ ]] ||
        die "unexpected version in $1/Plugin.ini: ${version}"
    echo "${version}"
}

# Zips the plugin folder in $1 into the archive $2 (an absolute path).
zip_plugin() {
    rm -f "$2"
    (cd "$1" && zip -q -r -X "$2" "${PLUGIN_NAME}")
}

archive() {
    local dist_dir="dist" out_dir version name
    local -a found=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dist-dir)
                [[ $# -ge 2 ]] || die "$1 requires an argument"
                dist_dir="$2"
                shift 2
                ;;
            -*) die "unknown option: $1" ;;
            *) break ;;
        esac
    done
    [[ $# -eq 1 ]] || { usage >&2; exit 2; }
    out_dir="$1"
    [[ -d "${dist_dir}/${PLUGIN_NAME}" ]] || die "no ${PLUGIN_NAME} folder in ${dist_dir}"
    version="$(version_of "${dist_dir}/${PLUGIN_NAME}")"
    read_platforms "${dist_dir}/${PLUGIN_NAME}"
    [[ ${#found[@]} -gt 0 ]] || die "no plugin in ${dist_dir}/${PLUGIN_NAME}"
    name="${PLUGIN_NAME}_${version}"
    if [[ ${#found[@]} -eq 1 ]]; then
        name+="_${found[0]}"
    fi
    mkdir -p "${out_dir}"
    out_dir="$(cd "${out_dir}" && pwd)"
    zip_plugin "${dist_dir}" "${out_dir}/${name}.zip"
    echo "${out_dir}/${name}.zip"
}

bundle() {
    local out_dir archive version="" this_version plugin_dir file platform
    local -a expected=() found=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --expect)
                [[ $# -ge 2 ]] || die "$1 requires an argument"
                expected+=("$2")
                shift 2
                ;;
            -*) die "unknown option: $1" ;;
            *) break ;;
        esac
    done
    [[ $# -ge 2 ]] || { usage >&2; exit 2; }
    out_dir="$1"
    shift
    mkdir -p "${out_dir}"
    out_dir="$(cd "${out_dir}" && pwd)"
    plugin_dir="${out_dir}/${PLUGIN_NAME}"
    [[ ! -e "${plugin_dir}" ]] || die "${plugin_dir} is already there"
    mkdir -p "${plugin_dir}"
    # Global, for the trap.
    extract="$(mktemp -d "${out_dir}/.extract.XXXXXX")"
    trap 'rm -rf "${extract}"' EXIT

    for archive in "$@"; do
        echo "Adding ${archive}"
        rm -rf "${extract:?}"/*
        unzip -q "${archive}" -d "${extract}"
        [[ -d "${extract}/${PLUGIN_NAME}" ]] || die "no ${PLUGIN_NAME} folder in ${archive}"
        this_version="$(version_of "${extract}/${PLUGIN_NAME}")"
        if [[ -z "${version}" ]]; then
            version="${this_version}"
        elif [[ "${this_version}" != "${version}" ]]; then
            die "${archive} has version ${this_version}, the archives before it ${version}"
        fi
        read_platforms "${extract}/${PLUGIN_NAME}"
        [[ ${#found[@]} -gt 0 ]] || die "no plugin in ${archive}"
        for platform in "${found[@]}"; do
            [[ ! -e "${plugin_dir}/Libs/${platform}" ]] ||
                die "${platform} is in more than one archive"
            mkdir -p "${plugin_dir}/Libs"
            mv "${extract}/${PLUGIN_NAME}/Libs/${platform}" "${plugin_dir}/Libs/${platform}"
        done
        rmdir "${extract}/${PLUGIN_NAME}/Libs" 2> /dev/null || true
        # The files every archive has (Plugin.ini, ReadMe.txt, Licences/...).
        while IFS= read -r file; do
            if [[ -e "${plugin_dir}/${file}" ]]; then
                cmp -s "${extract}/${PLUGIN_NAME}/${file}" "${plugin_dir}/${file}" ||
                    die "${file} in ${archive} differs from the one in the archives before it"
            else
                mkdir -p "$(dirname "${plugin_dir}/${file}")"
                cp -p "${extract}/${PLUGIN_NAME}/${file}" "${plugin_dir}/${file}"
            fi
        done < <(cd "${extract}/${PLUGIN_NAME}" && find . -type f | sed 's|^\./||')
    done
    # Archives with fewer common files than others.
    for archive in "$@"; do
        while IFS= read -r file; do
            unzip -l "${archive}" "${PLUGIN_NAME}/${file}" > /dev/null 2>&1 ||
                die "${archive} has no ${file}, which other archives have"
        done < <(cd "${plugin_dir}" && find . -mindepth 1 -maxdepth 2 -type f | sed 's|^\./||')
    done

    rm -rf "${extract}"
    read_platforms "${plugin_dir}"
    for platform in ${expected[@]+"${expected[@]}"}; do
        [[ -e "${plugin_dir}/Libs/${platform}" ]] || die "no plugin for ${platform}"
    done
    echo "Platforms:"
    printf '  %s\n' "${found[@]}"
    zip_plugin "${out_dir}" "${out_dir}/${PLUGIN_NAME}_${version}.zip"
    echo "${out_dir}/${PLUGIN_NAME}_${version}.zip"
}

case "${1:-}" in
    archive) shift; archive "$@" ;;
    bundle) shift; bundle "$@" ;;
    -h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
