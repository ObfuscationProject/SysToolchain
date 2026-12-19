import("systoolchain.config", {alias = "toolchain_config"})

local _REQUIRED_TOOLS = {
    "gcc", "g++", "as", "ld", "ar", "ranlib", "nm", "strip", "objcopy", "objdump", "readelf"
}

local function _tool(sdkdir, triple, name)
    return path.join(sdkdir, "bin", triple .. "-" .. name)
end

function verify_metadata(opt)
    opt = opt or {}
    local target = toolchain_config.resolve(opt.arch)
    local sdkdir = path.absolute(assert(opt.sdkdir, "metadata verification requires sdkdir"))
    local manifest = path.join(sdkdir, "share", "systoolchain", "manifest.txt")
    assert(os.isfile(manifest), "SysToolchain build manifest is missing: %s", manifest)
    local expected_manifest = toolchain_config.manifest(target)
    local actual_manifest = io.readfile(manifest)
    assert(actual_manifest == expected_manifest,
        "SysToolchain build manifest does not match the requested target/host: %s", manifest)

    local license_root = path.join(sdkdir, "share", "licenses", "systoolchain")
    local project_license = path.join(license_root, "SysToolchain-LICENSE")
    assert(os.isfile(project_license) and os.filesize(project_license) > 0,
        "SysToolchain license is missing or empty: %s", project_license)
    for _, name in ipairs(toolchain_config.source_names()) do
        local files = os.files(path.join(license_root, name, "*"))
        assert(#files > 0, "license files are missing for source component %s", name)
        for _, licensefile in ipairs(files) do
            assert(os.filesize(licensefile) > 0, "license file is empty: %s", licensefile)
        end
    end
    return true
end

local function _check_links(sdkdir, allow_absolute)
    local absolute = {}
    for _, entry in ipairs(os.filedirs(path.join(sdkdir, "**"))) do
        if os.islink(entry) then
            local target = os.readlink(entry)
            if path.is_absolute(target) then
                table.insert(absolute, string.format("%s -> %s", entry, target))
            else
                local resolved = path.absolute(path.join(path.directory(entry), target))
                assert(os.exists(resolved), "dangling relative symlink in toolchain: %s -> %s", entry, target)
            end
        end
    end
    if #absolute > 0 and not allow_absolute then
        raise("toolchain is not relocatable; found %d absolute symlink(s), first: %s",
              #absolute, absolute[1])
    elseif #absolute > 0 then
        cprint("${yellow}[verify] allowing %d legacy absolute symlink(s)${clear}", #absolute)
    end
end

local function _direct_smoke(target, sdkdir, workdir)
    local gcc = _tool(sdkdir, target.triple, "gcc")
    local gxx = _tool(sdkdir, target.triple, "g++")
    local fixture = path.join(os.projectdir(), "tests", "consumer", "src")
    local c_object = path.join(workdir, "start.o")
    local cxx_object = path.join(workdir, "smoke.o")
    local library = path.join(workdir, "libsmoke.a")
    local executable = path.join(workdir, "smoke.elf")
    local binary = path.join(workdir, "smoke.bin")

    os.vrunv(gcc, {
        "-ffreestanding", "-fno-builtin", "-fno-stack-protector",
        "-c", path.join(fixture, "start.c"), "-o", c_object
    })
    os.vrunv(gxx, {
        "-ffreestanding", "-fno-builtin", "-fno-exceptions", "-fno-rtti",
        "-c", path.join(fixture, "smoke.cpp"), "-o", cxx_object
    })
    os.vrunv(_tool(sdkdir, target.triple, "ar"), {"rcs", library, c_object, cxx_object})
    os.vrunv(_tool(sdkdir, target.triple, "ranlib"), {library})
    os.vrunv(gcc, {
        "-nostdlib", "-static", "-Wl,-e,_start",
        c_object, cxx_object, "-o", executable
    })
    os.vrunv(_tool(sdkdir, target.triple, "objdump"), {"-f", executable})
    os.vrunv(_tool(sdkdir, target.triple, "objcopy"), {"-O", "binary", executable, binary})
    assert(os.isfile(binary) and os.filesize(binary) > 0,
        "objcopy did not create a non-empty binary for %s", target.triple)
end

local function _check_cxx_runtime_archives(target, sdkdir)
    local gxx = _tool(sdkdir, target.triple, "g++")
    local ar = _tool(sdkdir, target.triple, "ar")
    for _, name in ipairs({"libstdc++.a", "libsupc++.a"}) do
        local archivefile = os.iorunv(gxx, {"-print-file-name=" .. name}):trim()
        assert(archivefile ~= name and os.isfile(archivefile) and os.filesize(archivefile) > 0,
            "G++ cannot locate a non-empty %s archive: %s", name, archivefile)
        local members = os.iorunv(ar, {"t", archivefile}):trim()
        assert(members ~= "", "C++ runtime archive has no readable members: %s", archivefile)
    end
end

-- Files that must carry the bundled graphics runtime. QEMU's GL displays and
-- virtio-gpu GL devices are modules, so the module directory is checked too.
local _QEMU_RUNTIME_FILES = {
    path.join("lib", "libepoxy.so.0"),
    path.join("lib", "libvirglrenderer.so.1"),
    path.join("libexec", "virgl_render_server"),
    path.join("lib", "qemu", "hw-display-virtio-gpu-gl.so"),
    path.join("lib", "qemu", "ui-opengl.so"),
    path.join("lib", "qemu", "ui-egl-headless.so"),
    path.join("lib", "qemu", "ui-gtk.so"),
    path.join("lib", "qemu", "ui-sdl.so")
}

-- Each plain virtio-gpu device must have its GL variant, and every GL variant
-- must expose the Venus, blob and host-memory properties.
local _QEMU_GL_DEVICES = {
    {plain = "virtio-gpu-pci", gl = "virtio-gpu-gl-pci"},
    {plain = "virtio-gpu-device", gl = "virtio-gpu-gl-device"},
    {plain = "virtio-vga", gl = "virtio-vga-gl"}
}

local function _listed(text, name)
    return text:find('name "' .. name .. '"', 1, true) ~= nil
end

local function _qemu_elf_files(sdkdir, target)
    local files = {path.join(sdkdir, "bin", target.qemu_system),
                   path.join(sdkdir, "libexec", "virgl_render_server")}
    table.join2(files, os.files(path.join(sdkdir, "lib", "*.so*")))
    table.join2(files, os.files(path.join(sdkdir, "lib", "qemu", "*.so")))
    return files
end

-- The emulator itself must keep the 0.1.0 runtime set (plus GModule from
-- GLib's own package): GL, GTK and SDL libraries belong to modules only, so a
-- consumer that installs nothing new still runs every non-GL machine.
local _QEMU_EMULATOR_NEEDED = {
    ["libc.so.6"] = true,
    ["libm.so.6"] = true,
    ["libz.so.1"] = true,
    ["libpixman-1.so.0"] = true,
    ["libglib-2.0.so.0"] = true,
    ["libgmodule-2.0.so.0"] = true
}

-- A relocatable archive may only find its own libraries relative to the
-- loading object. An absolute RUNPATH would point into the build machine.
local function _check_dynamic_sections(target, sdkdir)
    local readelf = _tool(sdkdir, target.triple, "readelf")
    local emulator = path.join(sdkdir, "bin", target.qemu_system)
    local checked = 0
    for _, file in ipairs(_qemu_elf_files(sdkdir, target)) do
        if os.isfile(file) and not os.islink(file) then
            local dynamic = os.iorunv(readelf, {"-d", file})
            for kind, value in dynamic:gmatch("%((R[UN]*PATH)%)%s+Library [rRuUnN]*path: %[([^%]]*)%]") do
                for entry in value:gmatch("[^:]+") do
                    assert(entry:startswith("$ORIGIN"),
                        "%s of %s is not $ORIGIN-relative: %s", kind, file, entry)
                end
            end
            if file == emulator then
                for library in dynamic:gmatch("%(NEEDED%)%s+Shared library: %[([^%]]+)%]") do
                    assert(_QEMU_EMULATOR_NEEDED[library],
                        "%s links %s; GL, GTK and SDL libraries belong to QEMU modules", file, library)
                end
            end
            checked = checked + 1
        end
    end
    assert(checked > 0, "no QEMU ELF files found to check under %s", sdkdir)
end

local function _check_qemu(target, sdkdir)
    local qemu = path.join(sdkdir, "bin", target.qemu_system)
    assert(os.isfile(qemu), "required QEMU system emulator is missing: %s", qemu)
    local graphics = toolchain_config.graphics_supported()
    if graphics then
        for _, file in ipairs(_QEMU_RUNTIME_FILES) do
            assert(os.isfile(path.join(sdkdir, file)), "bundled QEMU runtime file is missing: %s", file)
        end
        _check_dynamic_sections(target, sdkdir)
    end
    local version = os.iorunv(qemu, {"--version"})
    assert(version:find("QEMU emulator version " .. toolchain_config.qemu_version(), 1, true),
        "QEMU version mismatch: expected %s", toolchain_config.qemu_version())
    local machines = os.iorunv(qemu, {"-machine", "help"})
    assert(machines and machines:trim() ~= "", "QEMU machine list is empty: %s", qemu)
    local displays = os.iorunv(qemu, {"-display", "help"})
    local required_displays = graphics and {"none", "sdl", "gtk", "egl-headless"} or {"none", "sdl"}
    for _, display in ipairs(required_displays) do
        assert(displays:find("\n" .. display .. "\n", 1, true) or displays:find("\n" .. display .. "$"),
            "QEMU is missing the %s display backend: %s", display, qemu)
    end
    if not graphics then
        return
    end
    local devices = os.iorunv(qemu, {"-device", "help"})
    local gl_devices = 0
    for _, pair in ipairs(_QEMU_GL_DEVICES) do
        if _listed(devices, pair.plain) then
            assert(_listed(devices, pair.gl), "QEMU has %s but not %s: %s", pair.plain, pair.gl, qemu)
            local properties = os.iorunv(qemu, {"-device", pair.gl .. ",help"})
            for _, property in ipairs({"venus", "blob", "hostmem"}) do
                assert(properties:find("\n%s*" .. property .. "="),
                    "QEMU %s is missing the %s property: %s", pair.gl, property, qemu)
            end
            gl_devices = gl_devices + 1
        end
    end
    assert(gl_devices > 0, "QEMU has no virtio-gpu GL device: %s", qemu)
end

local function _consumer_smoke(target, sdkdir, workdir)
    local fixture = path.join(os.projectdir(), "tests", "consumer")
    local builddir = path.join(workdir, "consumer-build")
    local envs = {
        SYSTOOLCHAIN_SDKDIR = sdkdir,
        SYSTOOLCHAIN_TRIPLE = target.triple
    }
    os.vrunv("xmake", {
        "f", "-c", "-y", "-P", fixture,
        "-p", "cross", "-a", target.arch, "-m", "release",
        "--target_os=none", "-o", builddir
    }, {envs = envs})
    os.vrunv("xmake", {"-y", "-P", fixture, "-b", "systoolchain-smoke"}, {envs = envs})
end

function verify(opt)
    opt = opt or {}
    local target = toolchain_config.resolve(opt.arch)
    local sdkdir = path.absolute(assert(opt.sdkdir, "verify requires sdkdir"))
    assert(os.isdir(sdkdir), "toolchain SDK directory does not exist: %s", sdkdir)
    verify_metadata({arch = target.arch, sdkdir = sdkdir})

    for _, name in ipairs(_REQUIRED_TOOLS) do
        local program = _tool(sdkdir, target.triple, name)
        assert(os.isfile(program), "required tool is missing: %s", program)
    end
    local actual = os.iorunv(_tool(sdkdir, target.triple, "gcc"), {"-dumpmachine"}):trim()
    assert(actual == target.triple, "compiler target mismatch: expected %s, got %s", target.triple, actual)
    local gcc_version = os.iorunv(_tool(sdkdir, target.triple, "gcc"), {"-dumpfullversion"}):trim()
    assert(gcc_version == toolchain_config.gcc_version(),
        "GCC version mismatch: expected %s, got %s", toolchain_config.gcc_version(), gcc_version)
    local ld_version = os.iorunv(_tool(sdkdir, target.triple, "ld"), {"--version"})
    assert(ld_version:find(toolchain_config.binutils_version(), 1, true),
        "Binutils version mismatch: expected %s in linker version output",
        toolchain_config.binutils_version())
    local libgcc = os.iorunv(_tool(sdkdir, target.triple, "gcc"), {"-print-libgcc-file-name"}):trim()
    assert(os.isfile(libgcc), "GCC cannot locate libgcc: %s", libgcc)
    _check_cxx_runtime_archives(target, sdkdir)
    _check_qemu(target, sdkdir)
    _check_links(sdkdir, opt.allow_absolute_symlinks)

    local workdir = os.tmpfile({ramdisk = false}) .. ".systoolchain-verify"
    os.tryrm(workdir)
    os.mkdir(workdir)
    _direct_smoke(target, sdkdir, workdir)
    if not opt.skip_consumer then
        _consumer_smoke(target, sdkdir, workdir)
    end
    os.tryrm(workdir)
    print("[verify] %s passed (%s)", target.arch, target.triple)
    return true
end
