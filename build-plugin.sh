# What build.sh builds the QEMU-UAE plugin from, and how; build.sh sources this file. The other
# plugin repository (fs-uae-plugin-capsimg) has its own, with the same functions.
# shellcheck shell=bash
# The variables are build.sh's: it sets those used here, and uses those set here.
# shellcheck disable=SC2034,SC2154

# What --source-dir is a checkout of (build.sh's help).
PLUGIN_SOURCE="the QEMU-UAE builder (uae-ppc-plugin)"
# Where build.sh's arguments after -- go (its help).
PLUGIN_ARGUMENTS="QEMU's configure script"

# More of build.sh's help, for the variables only this plugin uses.
plugin_usage_environment() {
    cat <<EOF
  QEMU_UAE_DEPS_PREFIX
                     The prefix with GLib to build with. Default on macOS: <work-dir>/glib,
                     made by build-glib.sh; elsewhere the system's GLib.
  The builder's other variables (in its --help) are passed on.
EOF
}

# Builds the plugin into built_plugin with the builder (BUILDER_URL at BUILDER_COMMIT, or the
# checkout --source-dir names), which downloads the QEMU release, applies the patch deck and builds;
# its arguments go to QEMU's configure. Sets upstream_version (the QEMU release), licence_file and
# abi_version (for the readme).
plugin_build() {
    for var in BUILDER_URL BUILDER_COMMIT QEMU_VERSION; do
        [[ -n "${!var:-}" ]] || die "${var} is not set in plugin.env"
    done
    local builder_dir="${source_dir}"
    if [[ -z "${builder_dir}" ]]; then
        builder_dir="${work_dir}/uae-ppc-plugin"
        fetch_source "${BUILDER_URL}" "${BUILDER_COMMIT}" "${builder_dir}"
    fi

    # On macOS, GLib is linked statically from a prefix of its own (build-glib.sh), built for the
    # deployment target, unless QEMU_UAE_DEPS_PREFIX names another prefix: the only other GLib there
    # is Homebrew's, which users may not have, and which targets the build system's macOS version.
    if [[ "${os}" == "macOS" && -z "${QEMU_UAE_DEPS_PREFIX:-}" ]]; then
        export QEMU_UAE_DEPS_PREFIX="${work_dir}/glib"
        "${root}/build-glib.sh" ${jobs:+--jobs "${jobs}"} "${QEMU_UAE_DEPS_PREFIX}"
    fi

    # Features the builder's configure-qemu-uae leaves on, which the plugin has no use for and which
    # would add dependencies. REVIEW: send these upstream to configure-qemu-uae.
    #
    # TCG plugins (QEMU's own instrumentation plugins, loaded with -plugin) are on by default except
    # in static builds, and link GModule, which FS-UAE does not bundle on Linux.
    #
    # QEMU's default devices are every PPC board (Mac, PReP, Pegasos, AmigaOne, Sam460ex, e500,
    # 440) with its devices (virtio, USB, IDE, SCSI, network and display cards, PCI): about half of
    # the plugin, though QEMU-UAE makes only a CPU, on the none machine. Each device registers itself
    # when the library is loaded, so the linker cannot drop them; without them, QEMU 11.2.0's plugin
    # for x86_64 Linux is 8.1 MB instead of 15.3 MB (stripped).
    local -a configure_args=(--disable-plugins --without-default-devices)
    # QEMU's configure enables what it finds on the build system, even with no audio drivers, so the
    # plugin would need those libraries on the user's system too.
    if [[ "${os}" == "Linux" ]]; then
        configure_args+=(--disable-alsa --disable-pa --disable-sndio --disable-pipewire
                         --disable-jack --disable-oss --disable-libudev --disable-selinux
                         --disable-xkbcommon --disable-libkeyutils --disable-libdw
                         --disable-valgrind --disable-u2f --disable-linux-io-uring
                         --disable-blkio --disable-mpath --disable-af-xdp --disable-gio)
    fi
    # On Windows, the host CPU, as the builder's own workflow gives it.
    if [[ "${os}" == "Windows" ]]; then
        configure_args+=(--cpu="${cpu}")
    fi

    local qemu_work_dir="${work_dir}/qemu"
    QEMU_UAE_QEMU_VERSION="${QEMU_VERSION}" "${builder_dir}/build-qemu-uae-plugin.sh" \
        --clean --work-dir "${qemu_work_dir}" --output "${built_plugin}" \
        ${jobs:+--jobs "${jobs}"} -- "${configure_args[@]}" "$@"

    local qemu_dir="${qemu_work_dir}/qemu-${QEMU_VERSION}-uae"
    # The plugin API version the plugin reports to FS-UAE (qemu_uae_version), named in ReadMe.txt;
    # FS-UAE checks it when it loads the plugin, so it is not part of the package version.
    abi_version="$(awk '
        $1 == "#define" && $2 == "VERSION_MAJOR" { major = $3 }
        $1 == "#define" && $2 == "VERSION_MINOR" { minor = $3 }
        $1 == "#define" && $2 == "VERSION_REVISION" { revision = $3 }
        END { print major "." minor "." revision }
    ' "${qemu_dir}/uae/qemu-uae-main.c")"
    [[ "${abi_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
        die "could not read the plugin version from uae/qemu-uae-main.c (got ${abi_version})"
    upstream_version="${QEMU_VERSION}"
    licence_file="${qemu_dir}/COPYING"
}

# The rest of the plugin folder's ReadMe.txt, after its first line (the name and version).
plugin_readme() {
    cat <<EOF
The QEMU-UAE plugin gives FS-UAE PowerPC CPU emulation, for PPC accelerator boards such
as CyberStorm PPC and Blizzard PPC. Extract this folder into FS-UAE's Plugins folder.

It is QEMU ${QEMU_VERSION} with the QEMU-UAE patch deck (plugin API ${abi_version}), built by
https://github.com/FrodeSolheim/fs-uae-plugin-qemu-uae from:

- https://download.qemu.org/qemu-${QEMU_VERSION}.tar.xz
- ${BUILDER_URL%.git} at commit ${BUILDER_COMMIT}

QEMU-UAE is licensed under the GNU General Public License, version 2 (Licences/QEMU-UAE.txt).
EOF
}
