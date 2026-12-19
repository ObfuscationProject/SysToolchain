# SysToolchain plan

SysToolchain is the most finished component of the project: pinned sources,
SHA-256 verification, relocation checks and a release workflow. The items below
are what the kernel and OS plans need from it, in dependency order.

## 1. Publish the 0.1.0 release archives

`.github/workflows/release.yml` builds and uploads all ten archives when the tag
`v0.1.0` is pushed. The runs of 2026-07-23 and 2026-10-24 failed in all ten jobs
at the `qemu-system-*` link: `-Dprefer_static=true` linked QEMU fully statically,
and the SDL2 dependencies have no static archives. QEMU now links the host GLib,
Pixman, SDL2 and zlib dynamically with `--without-default-features`, and the job
declares `python3-tomli` and `gawk`. All ten targets were then built, verified,
packaged and re-verified after relocation in an `ubuntu:22.04` container with
the job's packages, and all ten kernel profiles pass `xmake test` on the
resulting archives (installed through `SYSTOOLCHAIN_BINARY_MIRROR`).

- Done 2026-10-25: the tag `v0.1.0` names that commit and the release workflow
  published all ten `*.tar.xz` archives with their `.sha256` files.
- ObfuscationKernel and ObfuscationOS default to the download path
  (`build_from_source = false`); the source build stays the documented fallback.

## 2. 0.1.1: QEMU with virgl and Venus (needed by Kernel graphics G3–G6)

Kernel `docs/plans/GPU.md` ("SysToolchain QEMU requirement") needs 3D
virtio-gpu in the pinned QEMU. Branch `feat/qemu-virgl` builds it:

- libepoxy 1.5.10 and virglrenderer 1.3.0 (Venus on, render server in
  `libexec/`) from SHA-256 pinned sources, built with the Meson wheel inside
  the QEMU source and bundled in the archive with `$ORIGIN` RUNPATHs. Ubuntu
  22.04 has no virglrenderer >= 1.0; GBM, libdrm, X11, GTK, libGL/libEGL and
  libvulkan stay host libraries. Linux hosts only; macOS source builds keep
  the SDL-only QEMU (untested).
- QEMU 10.2.0 with `--libdir=lib --enable-modules --enable-gtk
  --enable-opengl --enable-virglrenderer`: `egl-headless` and `gtk` displays,
  and `virtio-gpu-gl-device`, `virtio-gpu-gl-pci` (plus `virtio-vga-gl` on
  i386, x86_64, riscv32 and riscv64) with the `venus`, `blob` and `hostmem`
  properties on all ten emulators. The emulator binary still needs only libc,
  libm, zlib, Pixman, GLib and GModule; everything GL is a module.
- The verifier checks the bundled runtime, `$ORIGIN`-only RUNPATHs, the
  emulator's NEEDED set, the four displays, and the GL variant of every
  virtio-gpu device with its properties.

Qualified on 2026-12-18 (ObfuscationEvidence
`receipts/SysToolchain@d62a70c/feat/qemu-virgl/`, committed locally; d62a70c
is the build code that was qualified):

- All ten targets built, verified, packaged and re-verified after relocation
  in `ubuntu:22.04` with the workflow's packages. The host's compiler crashes
  (GCC internal compiler errors) forced retried attempts; every archive comes
  from one complete passing attempt.
- All ten kernel profiles pass `xmake test` on the archives, installed through
  `SYSTOOLCHAIN_BINARY_MIRROR` with a scratch copy of the recipe and kernel
  `xmake.lua` requiring 0.1.1.
- The pinned Debian 6.1 guest on `qemu-system-x86_64 -device
  virtio-gpu-gl-pci -display gtk,gl=on` under Xvfb (Ubuntu 24.04, Mesa
  llvmpipe) negotiates virgl: capsets VIRGL and VIRGL2, renderer
  `LLVMPIPE (LLVM 20.1.2, 256 bits)`. With `venus=on,blob=on,hostmem=256M`
  it also gets `+resource_blob +host_visible +context_init` and the Venus
  capset (id 4), and `virgl_render_server` runs.
- `egl-headless` could not be exercised: neither WSL2 nor the containers have
  a DRM render node.

Why 0.1.1 and not 0.2.0: the `*-elf` compilers are unchanged and QEMU stays
10.2.0; the archive only gains libraries and modules, and the existing
`none`/`sdl` use needs no new runtime package. 0.2.0 stays reserved for the
musl family below.

Remaining to release:

- Done 2026-12-19: merged as 96b0b95; the tag `v0.1.1` names it and the
  release workflow published all ten `*.tar.xz` archives with their `.sha256`
  files (the loongarch64 job's first attempt failed on a TLS error fetching
  GCC sources and passed on rerun).
- ObfuscationRepo: add `0.1.1` to the recipe (`add_versions("0.1.1",
  "v0.1.1")` in both source branches), take the expected `systoolchain=` value
  from `package:version_str()`, and for 0.1.1 also expect `epoxy=1.5.10`,
  `virglrenderer=1.3.0` and the `epoxy` and `virglrenderer` license
  directories. The source-build fallback needs the new `-dev` packages too.
- ObfuscationKernel and ObfuscationOS: `add_requires("systoolchain 0.1.1")`
  and CI cache key `systoolchain-0.1.1-...`. Non-GL CI jobs keep their runtime
  packages (`libglib2.0-0t64 libpixman-1-0 libsdl2-2.0-0`). GL gates add
  `libegl1 libgl1 libgl1-mesa-dri libvulkan1 mesa-vulkan-drivers xvfb`, run
  `xvfb-run -a qemu-system-... -device virtio-gpu-gl-pci,... -display gtk,gl=on`
  (hosted runners have no render node, so no `egl-headless`), and set
  `RENDER_SERVER_EXEC_PATH=<package>/libexec/virgl_render_server` for Venus.
- Venus needs `virtio-gpu-gl-pci`: QEMU 10.2's virtio-mmio has no shared
  memory region (`VIRTIO_MMIO_SHM_SEL` unimplemented), so the MMIO
  `virtio-gpu-gl-device` cannot expose `hostmem` to the guest. This settles
  the "unconfirmed over MMIO" rows of the GPU.md board table.
- Later: DRM native contexts need QEMU >= 11.0 (virglrenderer 1.3.0 is
  already enough); a small virglrenderer patch could locate the render server
  relative to the library and drop `RENDER_SERVER_EXEC_PATH`.

## 3. 0.2.0: hosted musl toolchains for the userland (needed by OS `feat/musl-primary`)

The freestanding `*-elf` compilers build the kernel and okcrt. A musl userland
needs, per architecture, a GCC configured for `<arch>-linux-musl` against the
pinned musl 1.2.5 sysroot, plus binutils that can produce PIC shared objects.

- Add a second toolchain family `<arch>-linux-musl` with the same reproducible
  builder: GCC 14.2 + Binutils 2.42, musl 1.2.5 headers/crt/libc, no glibc.
- Resolve the known blockers recorded in ObfuscationOS
  `docs/plans/contracts/`: MIPS PIC runtime (`DT_TEXTREL`), MIPS64 n64 linker,
  PPC secure-PLT runtime, LoongArch atomics.
- Release as `systoolchain 0.2.0`; the `*-elf` family is unchanged.

## 4. QEMU re-probes on 10.2.0

The LoongArch branch-to-NX probe recorded a recursive emulator fault on QEMU
8.2.2 (Kernel `docs/VALIDATION.md`). Re-run the kernel architecture probes on the
pinned 10.2.0 and record the result in the evidence repository.

## 5. Later

- macOS host release archives (source build is already supported).
- Package `e2fsprogs 1.47.2` host tools alongside QEMU so the OS can drop its
  Linux-kernel-image dependency for journalled ext4 images (OS worktree
  `fix/mkfs-e2fsprogs`).
