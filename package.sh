#!/usr/bin/env bash
# Makes the plugin's archives: one per platform from the dist directory build.sh writes, and the
# bundle with every platform, merged from those. The workflow (.github/workflows/build.yml) makes an
# archive in each build job and the bundle in its bundle job.
set -euo pipefail

usage() {
    cat <<EOF
Usage: $0 archive [--dist-dir DIR] OUT_DIR
       $0 bundle [--expect PLATFORM]... OUT_DIR ARCHIVE...

archive: puts the QEMU-UAE folder of the dist directory (default: dist) in a zip archive in
OUT_DIR, QEMU-UAE-<version>-<OS>-<arch>.zip when it has one platform, otherwise
QEMU-UAE-<version>.zip, and prints the archive's path.

bundle: merges the QEMU-UAE folders of the archives into OUT_DIR/QEMU-UAE, checking that they
have the same version and the same files besides their platforms' (<OS>/<arch>/), and that no
platform comes twice, and puts it in the archive OUT_DIR/QEMU-UAE-<version>.zip. With
--expect (such as --expect Linux/x86-64), fails when that platform is not there. Prints the
archive's path.
EOF
}

die() {
    echo "error: $*" >&2
    exit 1
}

# The platforms (<OS>/<arch>) in a QEMU-UAE folder: the folders with a plugin in them.
platforms() {
    (cd "$1" && find . -mindepth 3 -maxdepth 3 -type f \
        \( -name 'qemu-uae.so' -o -name 'qemu-uae.dll' \) | sed 's|^\./||; s|/[^/]*$||' | sort)
}

# Reads the platforms of the QEMU-UAE folder $1 into the array found (bash 3.2 has no mapfile).
read_platforms() {
    found=()
    local line
    while IFS= read -r line; do
        found+=("${line}")
    done < <(platforms "$1")
}

version_of() {
    local version
    [[ -f "$1/Version.txt" ]] || die "no Version.txt in $1"
    version="$(cat "$1/Version.txt")"
    [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+qemu[0-9][-.0-9a-z]*fs[0-9]+$ ]] ||
        die "unexpected version in $1/Version.txt: ${version}"
    echo "${version}"
}

# Zips the QEMU-UAE folder in $1 into the archive $2 (an absolute path).
zip_plugin() {
    rm -f "$2"
    (cd "$1" && zip -q -r -X "$2" QEMU-UAE)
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
    [[ -d "${dist_dir}/QEMU-UAE" ]] || die "no QEMU-UAE folder in ${dist_dir}"
    version="$(version_of "${dist_dir}/QEMU-UAE")"
    read_platforms "${dist_dir}/QEMU-UAE"
    [[ ${#found[@]} -gt 0 ]] || die "no plugin in ${dist_dir}/QEMU-UAE"
    name="QEMU-UAE-${version}"
    if [[ ${#found[@]} -eq 1 ]]; then
        name+="-${found[0]/\//-}"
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
    plugin_dir="${out_dir}/QEMU-UAE"
    [[ ! -e "${plugin_dir}" ]] || die "${plugin_dir} is already there"
    mkdir -p "${plugin_dir}"
    # Global, for the trap.
    extract="$(mktemp -d "${out_dir}/.extract.XXXXXX")"
    trap 'rm -rf "${extract}"' EXIT

    for archive in "$@"; do
        echo "Adding ${archive}"
        rm -rf "${extract:?}"/*
        unzip -q "${archive}" -d "${extract}"
        [[ -d "${extract}/QEMU-UAE" ]] || die "no QEMU-UAE folder in ${archive}"
        this_version="$(version_of "${extract}/QEMU-UAE")"
        if [[ -z "${version}" ]]; then
            version="${this_version}"
        elif [[ "${this_version}" != "${version}" ]]; then
            die "${archive} has version ${this_version}, the archives before it ${version}"
        fi
        read_platforms "${extract}/QEMU-UAE"
        [[ ${#found[@]} -gt 0 ]] || die "no plugin in ${archive}"
        for platform in "${found[@]}"; do
            [[ ! -e "${plugin_dir}/${platform}" ]] || die "${platform} is in more than one archive"
            mkdir -p "${plugin_dir}/${platform%/*}"
            mv "${extract}/QEMU-UAE/${platform}" "${plugin_dir}/${platform}"
            rmdir "${extract}/QEMU-UAE/${platform%/*}" 2> /dev/null || true
        done
        # The files every archive has (Plugin.ini, Version.txt, ReadMe.txt, Licenses/...).
        while IFS= read -r file; do
            if [[ -e "${plugin_dir}/${file}" ]]; then
                cmp -s "${extract}/QEMU-UAE/${file}" "${plugin_dir}/${file}" ||
                    die "${file} in ${archive} differs from the one in the archives before it"
            else
                mkdir -p "$(dirname "${plugin_dir}/${file}")"
                cp -p "${extract}/QEMU-UAE/${file}" "${plugin_dir}/${file}"
            fi
        done < <(cd "${extract}/QEMU-UAE" && find . -type f | sed 's|^\./||')
    done
    # Archives with fewer common files than others.
    for archive in "$@"; do
        while IFS= read -r file; do
            unzip -l "${archive}" "QEMU-UAE/${file}" > /dev/null 2>&1 ||
                die "${archive} has no ${file}, which other archives have"
        done < <(cd "${plugin_dir}" && find . -mindepth 1 -maxdepth 2 -type f | sed 's|^\./||')
    done

    rm -rf "${extract}"
    read_platforms "${plugin_dir}"
    for platform in ${expected[@]+"${expected[@]}"}; do
        [[ -e "${plugin_dir}/${platform}" ]] || die "no plugin for ${platform}"
    done
    echo "Platforms:"
    printf '  %s\n' "${found[@]}"
    zip_plugin "${out_dir}" "${out_dir}/QEMU-UAE-${version}.zip"
    echo "${out_dir}/QEMU-UAE-${version}.zip"
}

case "${1:-}" in
    archive) shift; archive "$@" ;;
    bundle) shift; bundle "$@" ;;
    -h|--help) usage ;;
    *) usage >&2; exit 2 ;;
esac
