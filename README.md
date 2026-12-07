# QEMU-UAE plugin for FS-UAE

This repository builds the QEMU-UAE plugin, which gives FS-UAE PowerPC CPU emulation for PPC accelerator boards (CyberStorm PPC, Blizzard PPC), and packages it in FS-UAE's plugin layout.

It holds no QEMU code of its own. The plugin is QEMU with the QEMU-UAE patch deck, built by the builder in [reinauer/uae-ppc-plugin](https://github.com/reinauer/uae-ppc-plugin), which WinUAE uses too. It is cloned from the fork [FrodeSolheim/uae-ppc-plugin](https://github.com/FrodeSolheim/uae-ppc-plugin), whose `main` mirrors upstream, so that builds do not depend on another repository staying available. `builder.env` pins the builder's commit and the QEMU release, and `build.sh` builds with them.

## Building

On Linux, install a C compiler, `ninja`, `pkg-config`, Python 3 with `venv`, and the development files for GLib and libslirp (on Debian and Ubuntu: `build-essential ninja-build pkg-config python3-venv libglib2.0-dev libslirp-dev`). The builder's README lists what macOS and Windows (MSYS2) need. Then run:

```sh
make
```

(`make` runs `./build.sh`; `make JOBS=8` limits the build jobs, which default to all CPUs, and `make clean` removes `build/` and `dist/`.)

This clones the builder at the pinned commit into `build/`, downloads the QEMU release (checking its SHA-256), applies the patch deck, builds the plugin, and writes it to `dist/QEMU-UAE/`:

```
QEMU-UAE/Plugin.ini
QEMU-UAE/Version.txt
QEMU-UAE/ReadMe.txt
QEMU-UAE/Licenses/QEMU-UAE.txt
QEMU-UAE/Linux/x86-64/qemu-uae.so
```

Building on several systems into the same `dist` directory adds a folder per operating system and architecture: `Linux/ARM64/qemu-uae.so`, `Windows/x86-64/qemu-uae.dll`, `macOS/ARM64/qemu-uae.so` and so on. `./build.sh --help` lists the options; `--builder-dir` builds with a local builder checkout as it is, for trying changes to the patch deck.

## Installing

Copy the `QEMU-UAE` folder into the `Plugins` folder of FS-UAE's data directory.

## Versions

A package version such as `3.8.2qemu11.1.4fs1` has three parts: the plugin ABI version the plugin reports to FS-UAE (`3.8.2`, from the patch deck), the QEMU release (`11.1.4`), and the package revision (`PACKAGE_REVISION` in `builder.env`, which counts packages made from the same builder commit and QEMU release).

## Updating the builder

First bring the fork's `main` up to date with upstream (GitHub's "Sync fork", or `git pull upstream main` and a push in a clone of the fork), since `build.sh` fetches the pinned commit from the fork. Then change `BUILDER_COMMIT` (and `QEMU_VERSION`, if the builder's default release changed) in `builder.env`, set `PACKAGE_REVISION` back to 1, and build. To build with a patch that is not upstream yet, put it on a branch in the fork (the branch of its pull request to upstream) and point `BUILDER_COMMIT` at it, until upstream takes it.

## Debian packaging

`debian/` is still the packaging of the old QEMU 2.2 based plugin (a `qemu-uae` submodule, installed in `/usr/lib/fs-uae/plugins/qemu-uae/`), and does not build this one yet.

## Licence

QEMU-UAE is licensed under the GNU General Public License, version 2. The scripts in this repository are licensed under the GNU General Public License, version 2 or later.
