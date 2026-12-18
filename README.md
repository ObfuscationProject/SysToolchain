# SysToolchain

SysToolchain is the reproducible, relocatable GCC/Binutils and QEMU build for
ObfuscationOS and ObfuscationKernel. The repository contains the complete build
orchestration, verification, packaging, and release automation. All project-owned
build logic is Lua executed by xmake; there are no project shell scripts.

The current SysToolchain release is **0.1.0**; this tree builds **0.1.1**,
which adds 3D virtio-gpu support to QEMU. It pins:

- GCC 14.2.0
- Binutils 2.42
- GMP 6.2.1
- MPFR 4.1.0
- MPC 1.2.1
- ISL 0.24
- DTC 1.6.1
- libepoxy 1.5.10
- virglrenderer 1.3.0
- QEMU 10.2.0

Every upstream archive is verified against a SHA-256 value stored in
`xmake/modules/systoolchain/config.lua` before it is extracted. No downstream
patches are currently applied.

## Targets

One independent toolchain is built for each canonical target. Aliases resolve to
the same target and release artifact.

| Canonical arch | Target triple | QEMU executable | Accepted aliases |
| --- | --- | --- | --- |
| `i386` | `i386-elf` | `qemu-system-i386` | `x86` |
| `x86_64` | `x86_64-elf` | `qemu-system-x86_64` | `x64`, `amd64` |
| `aarch64` | `aarch64-elf` | `qemu-system-aarch64` | `arm64` |
| `arm32` | `arm-none-eabi` | `qemu-system-arm` | `arm` |
| `rv64` | `riscv64-elf` | `qemu-system-riscv64` | `riscv64` |
| `rv32` | `riscv32-elf` | `qemu-system-riscv32` | `riscv32` |
| `loongarch64` | `loongarch64-elf` | `qemu-system-loongarch64` | `loong64` |
| `mips` | `mips-elf` | `qemu-system-mips` | — |
| `mips64` | `mips64-elf` | `qemu-system-mips64` | — |
| `ppc` | `powerpc-eabi` | `qemu-system-ppc` | `powerpc` |

These are bare-metal/freestanding toolchains. They intentionally do not contain
a hosted C library such as glibc or newlib.

## Requirements

Source builds are supported on Linux and macOS hosts and require:

- xmake 3.0.9 or newer
- a host C and C++ compiler
- GNU Make
- GNU m4 and GNU awk (GCC generates LoongArch option tables with gawk)
- Ninja, pkg-config, and Python 3 with venv support (and `tomli` before Python 3.11)
- GLib, Pixman, and SDL2 development files
- on Linux, for the QEMU graphics stack: EGL, GBM, libdrm, X11 and GTK 3
  development files, and PyYAML (virglrenderer generates its format tables
  with it)
- a tar implementation and xz support for release packaging

On Ubuntu/Debian (`python3-tomli` is only needed before Python 3.11, for
example on Ubuntu 22.04):

```console
sudo apt-get install \
    build-essential gawk m4 texinfo xz-utils ninja-build pkg-config python3-venv python3-tomli \
    libglib2.0-dev libpixman-1-dev libsdl2-dev \
    python3-yaml libegl-dev libgbm-dev libdrm-dev libx11-dev libgtk-3-dev
```

QEMU is configured with `--without-default-features` so that no host library
is picked up by accident, and with `--enable-modules`. The emulator itself
links only the host C library, GLib (with GModule), Pixman and zlib. The
OpenGL helpers, the display backends and the virtio-gpu GL devices are modules
under `lib/qemu/` and load the bundled libepoxy and virglrenderer and their
host libraries only when they are used. A host running a prebuilt release
archive therefore needs, for example on Ubuntu 24.04:

```console
# Always: every machine with -display none or sdl.
sudo apt-get install libglib2.0-0t64 libpixman-1-0 libsdl2-2.0-0
# Only for the OpenGL displays and the virtio-gpu GL devices (see Graphics).
sudo apt-get install libgbm1 libdrm2 libx11-6 libegl1 libgl1 libgtk-3-0t64 \
    libgl1-mesa-dri libvulkan1 mesa-vulkan-drivers
```

A missing optional library only affects the module that needs it: QEMU
still starts every other display and device. `-display help` and
`-device help` list all built modules regardless, so a module whose host
library is missing fails only when it is selected. On Ubuntu 24.04 the
`libsdl2-2.0-0` package already pulls in GTK, GBM, libdrm and X11; the GL
modules then need only the Mesa GL/EGL drivers (and the Vulkan loader and a
driver for Venus).

## Build

Build one target into the default `build/toolchains/<triple>` directory:

```console
xmake build-toolchain --arch=x86_64 --jobs=8
```

Choose an explicit installation prefix and cache directories:

```console
xmake build-toolchain \
    --arch=rv64 \
    --prefix=/opt/systoolchain/riscv64-elf \
    --source-dir=$HOME/.cache/systoolchain/sources \
    --build-dir=$HOME/.cache/systoolchain/build \
    --jobs=8
```

The equivalent cache environment variables are:

- `SYSTOOLCHAIN_SOURCE_CACHE`
- `SYSTOOLCHAIN_BUILD_CACHE`
- `SYSTOOLCHAIN_JOBS`
- `SYSTOOLCHAIN_HOST_CC` and `SYSTOOLCHAIN_HOST_CXX`

When no job count is supplied, SysToolchain caps the local default at eight
parallel GNU Make/Ninja jobs. An explicit `--jobs`/`SYSTOOLCHAIN_JOBS` value is
honored; if a parallel build fails, the builder retries unfinished work once
with `-j1` before reporting the failure. This makes source installs resilient to
transient host compiler/resource failures without hiding reproducible ones.

For a fully offline build, put all ten archives listed below in one directory and
pass `--source-mirror=DIR`, or set `SYSTOOLCHAIN_SOURCE_MIRROR`. The same pinned
checksums are enforced for a mirror.

```text
gcc-14.2.0.tar.xz
binutils-2.42.tar.xz
gmp-6.2.1.tar.bz2
mpfr-4.1.0.tar.bz2
mpc-1.2.1.tar.gz
isl-0.24.tar.bz2
dtc-1.6.1.tar.xz
libepoxy-1.5.10.tar.xz
virglrenderer-1.3.0.tar.gz
qemu-10.2.0.tar.xz
```

`--force` discards a matching installed toolchain and rebuilds it. A fresh build
replaces the selected prefix, so the prefix must be dedicated to SysToolchain.

## What the build does

The Lua builder performs out-of-tree builds in this order:

1. Download, SHA-256 verify, and extract all pinned sources.
2. Link the pinned GMP, MPFR, MPC, and ISL source trees into the GCC source tree,
   and the pinned DTC source into QEMU's local Meson subprojects directory.
3. Configure and install Binutils with a sysroot and without NLS, GDB, or the
   simulator.
4. Configure GCC for C and C++ without target headers, hosted libstdc++, SSP,
   Quadmath, OpenMP, precompiled libstdc++ headers, or multilib.
5. Build and install `gcc`, target `libgcc`, and freestanding target `libstdc++`.
6. Install the Meson wheel shipped inside the QEMU source into a private
   virtual environment (offline), and build libepoxy and virglrenderer (with
   Venus) with it into the prefix.
7. Build the matching QEMU system emulator with TCG, Pixman, modules for SDL,
   GTK, OpenGL, `egl-headless` and the virtio-gpu GL devices, and the target's
   normal upstream machine/device set. Every bundled ELF file gets an
   `$ORIGIN`-relative RUNPATH; the epoxy/virglrenderer headers and pkg-config
   files are removed again after QEMU is built.
8. Install component license texts and a machine-readable build manifest.

The upstream `configure`, GNU Make, and Ninja programs are invoked directly with
`os.vrunv` from Lua. They remain upstream build tools, not SysToolchain scripts.

## Verify

Run the complete smoke suite against an installed target:

```console
xmake verify-toolchain \
    --arch=x86_64 \
    --sdkdir=build/toolchains/x86_64-elf
```

Verification checks all compiler/binutils programs, `-dumpmachine`, `libgcc`,
the matching package-owned QEMU version/machine/display capabilities, the
bundled graphics runtime (libepoxy, virglrenderer, the Venus render server and
the QEMU modules), that every QEMU-side RUNPATH is `$ORIGIN`-relative, that each
`virtio-gpu-pci`/`virtio-gpu-device`/`virtio-vga` has its GL variant with the
`venus`, `blob` and `hostmem` properties, that the `none`, `sdl`, `gtk` and
`egl-headless` displays are available, symlink relocation safety, C and C++ compilation, static archive creation, freestanding
linking, `objdump`, `objcopy`, and the xmake consumer fixture under
`tests/consumer`.

The verifier rejects every absolute symlink. The
`--allow-absolute-symlinks` switch exists only to diagnose old project-local
toolchains and must never be used for a release.

Validate target mappings and all source metadata without downloading or building:

```console
xmake test-matrix
```

## Package and release assets

Create a verified relocatable archive and checksum:

```console
xmake package-toolchain \
    --arch=x86_64 \
    --sdkdir=build/toolchains/x86_64-elf \
    --output-dir=build/release
```

For a Linux x86_64 host the outputs are:

```text
systoolchain-0.1.1-linux-x86_64-x86_64-elf.tar.xz
systoolchain-0.1.1-linux-x86_64-x86_64-elf.tar.xz.sha256
```

The archive root directly contains `bin/`, `lib/`, `libexec/`, `share/`, and the
target directory; it does not add another wrapper directory. Packaging verifies
the installed tree, creates the archive, extracts it at a different path, and
verifies the relocated copy again.

Pushing the immutable stable tag `v0.1.1` runs
`.github/workflows/release.yml`. Ten Ubuntu 22.04 jobs independently build and
verify the target matrix, then a release job uploads every archive and `.sha256`
file to GitHub Release `v0.1.1`. (`v0.1.0` was released from the previous
workflow revision.) Ubuntu 22.04 is deliberately fixed so released
host executables do not accidentally acquire a newer `ubuntu-latest` glibc
baseline.

## Relocation contract

GCC natively discovers builtin and C++ headers relative to its executable. The
old ObfuscationOS/ObfuscationKernel build scripts created a flattened top-level
`include/` tree with absolute symlinks into the build machine. SysToolchain never
creates that tree. Consumers must use the compiler's native layout and must not
add package-cache paths to reproduce it.

QEMU is configured as a relocatable installation and discovers firmware/data
under the package's `share/qemu` directory and its modules under `lib/qemu`.
The emulator, its modules, the bundled libraries and the Venus render server
find each other through `$ORIGIN`-relative RUNPATHs. The one compiled-in
absolute path is virglrenderer's render server location (see Graphics). Consumers obtain its absolute path
from the resolved package; machine, CPU, device, disk, and display arguments
remain project-owned configuration.

Release artifacts are host-specific as well as target-specific: a compiler built
for Linux x86_64 cannot run on macOS or another host architecture. The host and
target are therefore both part of every asset name.

## Graphics

From 0.1.1 every emulator built on a Linux host has 3D virtio-gpu through
virglrenderer (other hosts keep the SDL-only emulator):

- Devices: `virtio-gpu-gl-device` (virtio-mmio) next to every
  `virtio-gpu-device`, and `virtio-gpu-gl-pci` and `virtio-vga-gl` where the
  target has the PCI and VGA variants. All of them take `venus=`, `blob=` and
  `hostmem=`.
- Displays: `egl-headless` and `gtk` (with `gl=on`), besides `sdl` and `none`.

| Emulator | GL devices |
| --- | --- |
| `qemu-system-i386`, `-x86_64`, `-riscv64`, `-riscv32` | `virtio-gpu-gl-device`, `virtio-gpu-gl-pci`, `virtio-vga-gl` |
| `qemu-system-aarch64`, `-arm`, `-loongarch64`, `-mips`, `-mips64`, `-ppc` | `virtio-gpu-gl-device`, `virtio-gpu-gl-pci` |

Whether a machine can host the PCI variant (and how large a `hostmem` window
fits) is a property of the board, not of the emulator build.

virgl (OpenGL) needs a GL display and a host OpenGL 3.x or GLES 3 driver:

```console
qemu-system-x86_64 ... -device virtio-gpu-gl-pci -display egl-headless
```

`egl-headless` opens a DRM render node (`/dev/dri/renderD*`). A host without
one (WSL2, GitHub-hosted runners) cannot use it: QEMU stops with
`egl: no drm render node available`. There, run the `gtk` display under Xvfb;
Mesa's llvmpipe renders:

```console
xvfb-run -a -s "-screen 0 1280x1024x24" \
    qemu-system-x86_64 ... -device virtio-gpu-gl-pci -display gtk,gl=on
```

`-display sdl,gl=on` with `SDL_VIDEODRIVER=offscreen` is not a substitute:
virglrenderer fails with `Unable to create OpenGL context >= 3.0`.

Venus (Vulkan) additionally needs blob resources, a host memory window and a
host Vulkan driver with external memory. With Mesa's lavapipe as the only host
driver the guest is offered the Venus capset; running guest Vulkan on it has
not been tested yet:

```console
RENDER_SERVER_EXEC_PATH=<root>/libexec/virgl_render_server \
    qemu-system-x86_64 ... \
    -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M -display ...
```

- Only `virtio-gpu-gl-pci` can carry Venus. QEMU 10.2's virtio-mmio transport
  has no shared memory region (`VIRTIO_MMIO_SHM_SEL` is unimplemented), so
  `hostmem` on `virtio-gpu-gl-device` never reaches the guest.
- `RENDER_SERVER_EXEC_PATH` is required whenever the archive is not at the
  prefix it was built for, which includes every release archive.
  virglrenderer compiles in the absolute path of its render server and, when
  QEMU initialises the renderer with `venus=on`, forks and executes it (QEMU
  does not hand it a server socket). Without the variable the `exec` fails
  silently: the guest is still offered the Venus capset, but the forked child
  exits instead of becoming `virgl_render_server`, so no Venus context can be
  created. Non-Venus devices never start the server.

## Package consumption

The `systoolchain` package in ObfuscationRepo provides two installation paths:

- download the matching GitHub Release archive (the default);
- build locally from this repository's tagged Lua/xmake source with the package's
  source-build configuration enabled.

Moving a consumer from 0.1.0 to 0.1.1 needs the recipe to list `0.1.1` and to
expect `epoxy=1.5.10`, `virglrenderer=1.3.0` and their license directories in
the manifest; ObfuscationKernel and ObfuscationOS then require
`systoolchain 0.1.1`. Their existing QEMU runtime packages stay sufficient for
non-GL machines (see `PLAN.md`, item 2).

Projects should select it as an xmake package toolchain rather than copying its
installation into a project-local `toolchains/` directory. See ObfuscationRepo's
package recipe for the exact `add_repositories`, `add_requires`, and
`set_toolchains` declarations.

## Source integrity

| Component | SHA-256 |
| --- | --- |
| GCC 14.2.0 | `a7b39bc69cbf9e25826c5a60ab26477001f7c08d85cec04bc0e29cabed6f3cc9` |
| Binutils 2.42 | `f6e4d41fd5fc778b06b7891457b3620da5ecea1006c6a4a41ae998109f85a800` |
| GMP 6.2.1 | `eae9326beb4158c386e39a356818031bd28f3124cf915f8c5b1dc4c7a36b4d7c` |
| MPFR 4.1.0 | `feced2d430dd5a97805fa289fed3fc8ff2b094c02d05287fd6133e7f1f0ec926` |
| MPC 1.2.1 | `17503d2c395dfcf106b622dc142683c1199431d095367c6aacba6eec30340459` |
| ISL 0.24 | `fcf78dd9656c10eb8cf9fbd5f59a0b6b01386205fe1934b3b287a0a1898145c0` |
| DTC 1.6.1 | `65cec529893659a49a89740bb362f507a3b94fc8cd791e76a8d6a2b6f3203473` |
| libepoxy 1.5.10 | `072cda4b59dd098bba8c2363a6247299db1fa89411dc221c8b81b8ee8192e623` |
| virglrenderer 1.3.0 | `065bc56e89e6f631f96101cd62eba0748e48eb888b434edc86e89d05395e76f3` |
| QEMU 10.2.0 | `9e30ad1b8b9f7b4463001582d1ab297f39cfccea5d08540c0ca6d6672785883a` |

## Licensing

SysToolchain's own Lua code is MIT licensed. Built archives contain GCC,
Binutils, DTC, libepoxy, virglrenderer, QEMU, their target runtime/data files, and prerequisite code under
their respective upstream licenses. The builder copies available upstream
top-level license files into `share/licenses/systoolchain/`. The exact
corresponding source URLs, versions, hashes, and complete build instructions are
retained in this repository.
