"""Build and translate each selected library without invoking zig build."""

load(":recipe.bzl", "LIBRARIES", "SOURCES", "ZIG_SOURCES")

def _quote(s):
    return "'" + s.replace("'", "'\\''") + "'"

def native_libraries():
    for name, lib in SOURCES.items():
        source = "@%s_src//:source.tar.gz" % name
        native.genrule(
            name = name + "_archive",
            srcs = [source],
            outs = [name + ".tar.gz"],
            cmd = "cp $< $@",
        )
        if name in ZIG_SOURCES:
            continue
        native.genrule(
            name = name + "_native",
            srcs = [source, "compile.sh"],
            outs = [name + ".a", name + ".zig"],
            cmd = """
                export ZIG_GLOBAL_CACHE_DIR=$$PWD/cache
                mkdir source
                tar xzf $(location {source}) --strip-components=1 -C source
                bash compile.sh source out "$$(command -v zig)" native {args}
                cp out/{archive} $(location {name}.a)
                printf '%s' {header} > bindings.h
                zig translate-c -lc -Isource/{include} {generated} bindings.h > $(location {name}.zig)
            """.format(
                source = source,
                args = " ".join([_quote(s) for s in lib.args]),
                name = name,
                archive = lib.archive,
                header = _quote(lib.header),
                include = lib.include,
                generated = "-Iout/" + lib.generated if lib.generated else "",
            ),
        )

def probe(name, enabled = []):
    srcs = ["main.zig", "root.zig"]
    links = ["-lc"]
    imports = []
    modules = []
    options = []
    for key, lib in LIBRARIES.items():
        if lib.optional:
            options.append("pub const %s = %s;" % (key, "true" if key in enabled else "false"))
            if key not in enabled:
                continue
        srcs.extend([key + ".a", key + ".zig"])
        links.append("$(location %s.a)" % key)
        links.extend(["-l" + s for s in lib.links])
        imports.append("--dep " + key)
        modules.append("-M%s=$(location %s.zig)" % (key, key))
    native.genrule(
        name = name,
        srcs = srcs,
        outs = [name + ".txt"],
        cmd = """
            export ZIG_GLOBAL_CACHE_DIR=$$PWD/cache
            printf '%s' {options} > options.zig
            zig build-exe {links} --dep cares_probe -Mroot=main.zig \
                --dep options {imports} -Mcares_probe=root.zig -Moptions=options.zig \
                {modules} -femit-bin=probe
            ./probe 2> $@
        """.format(
            options = _quote("\n".join(options)),
            links = " ".join(links),
            imports = " ".join(imports),
            modules = " ".join(modules),
        ),
    )
