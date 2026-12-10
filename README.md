# QEMU-UAE plugin for FS-UAE

This repository builds the QEMU-UAE plugin, which gives FS-UAE PowerPC CPU emulation for PPC accelerator boards (CyberStorm PPC, Blizzard PPC), and packages it in FS-UAE's plugin layout.

It holds no QEMU code of its own. The plugin is QEMU with the QEMU-UAE patch deck, built by the builder in [reinauer/uae-ppc-plugin](https://github.com/reinauer/uae-ppc-plugin), which WinUAE uses too. It is cloned from the fork [FrodeSolheim/uae-ppc-plugin](https://github.com/FrodeSolheim/uae-ppc-plugin), whose `main` mirrors upstream, so that builds do not depend on another repository staying available. `plugin.env` pins the builder's commit and the QEMU release, and `build.sh` builds with them.

## Building

On Linux, install a C compiler, `ninja`, `pkg-config`, Python 3 with `venv`, and the development files for GLib and zlib (on Debian and Ubuntu: `build-essential ninja-build pkg-config python3-venv libglib2.0-dev zlib1g-dev`). On macOS, install the Xcode command line tools, and `meson`, `ninja` and `pkg-config` (Homebrew's `meson ninja pkgconf`). On Windows, use an MSYS2 CLANG64 or CLANGARM64 shell with the packages the workflow installs (`.github/workflows/build.yml`). Then run:

```sh
make
```

(`make` runs `./build.sh`; `make JOBS=8` limits the build jobs, which default to all CPUs, and `make clean` removes `build/`, `dist/` and `archives/`.)

This clones the builder at the pinned commit into `build/`, downloads the QEMU release (checking its SHA-256), applies the patch deck, builds the plugin, and writes it to `dist/QEMU-UAE/`:

```
QEMU-UAE/Plugin.ini
QEMU-UAE/ReadMe.txt
QEMU-UAE/Licences/QEMU-UAE.txt
QEMU-UAE/Libs/x86_64-linux-gnu/qemu-uae.so
```

The plugin goes in `Libs/<triplet>/`, named by the triplet FS-UAE's dists use for the platform, as their own libraries do. Building on several systems into the same `dist` directory adds a folder per platform: `Libs/aarch64-linux-gnu/qemu-uae.so`, `Libs/x86_64-w64-mingw32/qemu-uae.dll`, `Libs/arm64-apple-darwin/qemu-uae.so` and so on. `./build.sh --help` lists the options; `--source-dir` builds with a local builder checkout as it is, for trying changes to the patch deck.

The plugin links GLib. On Linux it uses the one FS-UAE has already loaded (FS-UAE's Linux dist bundles it), otherwise the system's, which every desktop system has; on Windows the builder links MSYS2's statically. On macOS, `build.sh` first builds GLib as static libraries for the deployment target (`MACOS_DEPLOYMENT_TARGET` in `plugin.env`) into `build/glib`, with `build-glib.sh`, so that the plugin needs neither Homebrew nor a newer macOS (`QEMU_UAE_DEPS_PREFIX` names another prefix to use).

`./check.sh dist/QEMU-UAE/Libs/<triplet>/qemu-uae.so` (`.dll` on Windows) checks that the plugin runs on other systems than the one it was built on: that it only links libraries every system of its kind has, and on macOS that it is for the deployment target. QEMU's configure turns on what it finds on the build system, so a dependency on something else shows up there; turn it off in `build.sh`. `build.sh` also turns off QEMU's TCG plugins (`--disable-plugins`), which would link GModule.

`./package.sh archive OUT_DIR` puts `dist/QEMU-UAE` in a zip archive, and `./package.sh bundle OUT_DIR ARCHIVE...` merges archives of several platforms into one (`./package.sh --help`).

## Shared with the other plugins

[fs-uae-plugin-capsimg](https://github.com/FrodeSolheim/fs-uae-plugin-capsimg) and [fs-uae-plugin-floppybridge](https://github.com/FrodeSolheim/fs-uae-plugin-floppybridge) build the CAPSImg and FloppyBridge plugins the same way, and these files are the same in all three repositories: `build.sh`, `check.sh`, `package.sh`, `macos-sign.sh`, `.github/workflows/build.yml`, `Makefile`, `.gitattributes` and `.gitignore`. What differs is in `plugin.env` (the plugin's name, what it is built from, and the packages the workflow installs) and `build-plugin.sh` (how it is built, its version and its readme text), which `build.sh` sources; `build-glib.sh` is only here. Change the shared files in every repository, and check that they are still the same with `diff -r`, or:

```sh
for f in build.sh check.sh package.sh macos-sign.sh .github/workflows/build.yml Makefile .gitattributes .gitignore; do
    cmp "$f" ../fs-uae-plugin-capsimg/"$f"
    cmp "$f" ../fs-uae-plugin-floppybridge/"$f"
done
```

## Workflow

`.github/workflows/build.yml` builds the plugin for Linux, Windows and macOS, each on x86-64 and ARM64, for pushes and pull requests to `main` and by hand. Each build job checks its plugin and keeps its archive, `QEMU-UAE_<version>_<triplet>.zip` (underscores between the parts, since the triplet has hyphens), as an artifact; the bundle job then merges them into `QEMU-UAE_<version>.zip`, with every platform, kept as an artifact too. Linux is built on Ubuntu 24.04, as FS-UAE's Linux dists, and Windows natively with MSYS2 (CLANG64 and CLANGARM64).

For a tag `v<version>` (such as `v11.1.4fs0`), the workflow also puts the bundle, the archives and `SHA256SUMS` in the tag's GitHub Release. Either push the tag, and the workflow makes a draft release, with the bundle's `ReadMe.txt` as its notes, to be checked and published by hand; or make the release on GitHub's release page, which makes the tag, and the workflow adds the files to it (and the notes, when it has none). The workflow replaces the files of a draft when it runs again, but never those of a published release.

### Signing the macOS plugin

The signed FS-UAE app for macOS runs with the hardened runtime and library validation, and loads only libraries signed with its own Team ID. `macos-sign.sh` signs the macOS plugin with FrodeSolheim's Developer ID and notarizes it, with the secrets FS-UAE's workflow uses (`MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`, `NOTARYTOOL_APPLE_ID`, `NOTARYTOOL_PASSWORD` and `NOTARYTOOL_TEAM_ID`; see `./macos-sign.sh --help`). The workflow signs tag builds, which fail without the secrets, and other pushes and manual runs when the secrets are there (`MACOS_SIGNING`); pull requests are never signed.

## Installing

Copy the `QEMU-UAE` folder into the `Plugins` folder of FS-UAE's data directory.

## Versions

A package version such as `11.1.4fs0` is the QEMU release (`11.1.4`), then `fs` and the package revision (`PACKAGE_REVISION` in `plugin.env`, which counts packages made from the same builder commit and QEMU release, from 0), as in the other FS-UAE plugins (CAPSImg's `5.1fs3`). The plugin API version the plugin reports to FS-UAE (such as `3.8.2`, from the patch deck) is not part of it, since FS-UAE checks that itself when it loads the plugin; the package's `ReadMe.txt` names it. Until `11.1.4fs0`, versions began with it (`3.8.2qemu11.1.4fs1`), which FS-UAE Launcher took for older than the QEMU 2.2 plugin's `3.8.2qemu2.2.0`, since it compares what follows the numbers as text.

## Updating the builder

First bring the fork's `main` up to date with upstream (GitHub's "Sync fork", or `git pull upstream main` and a push in a clone of the fork), since `build.sh` fetches the pinned commit from the fork. Then change `BUILDER_COMMIT` (and `QEMU_VERSION`, if the builder's default release changed) in `plugin.env`, set `PACKAGE_REVISION` back to 0, and build. `plugin.env` also pins the GLib release for macOS (`GLIB_VERSION` and its `GLIB_SHA256`). To build with a patch that is not upstream yet, put it on a branch in the fork (the branch of its pull request to upstream) and point `BUILDER_COMMIT` at it, until upstream takes it.

## Debian packaging

`debian/` is still the packaging of the old QEMU 2.2 based plugin (a `qemu-uae` submodule, installed in `/usr/lib/fs-uae/plugins/qemu-uae/`), and does not build this one yet.

## Licence

QEMU-UAE is licensed under the GNU General Public License, version 2. The scripts in this repository are licensed under the GNU General Public License, version 2 or later.
