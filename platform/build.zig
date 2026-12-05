const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // In a browser page (wasm32-wasi) the platform is the page's: no wgpu-native, no
    // frameworks, frames drawn on the CPU (`src/web/`).
    if (target.result.os.tag == .wasi) {
        return add_web(b, target, optimize);
    }

    // wgpu-native: the WebGPU C API, prebuilt for each CPU (fetched by build.zig.zon), linked
    // statically.
    const wgpu_name = switch (target.result.cpu.arch) {
        .aarch64 => "wgpu_macos_aarch64",
        .x86_64 => "wgpu_macos_x86_64",
        else => @panic("wgpu-native: no build for this CPU"),
    };
    const wgpu_pkg = b.lazyDependency(wgpu_name, .{}) orelse return;
    const wgpu_c = b.addTranslateC(.{
        .root_source_file = b.path("src/wgpu.h"),
        .target = target,
        .optimize = optimize,
    });
    wgpu_c.addIncludePath(wgpu_pkg.path("include"));
    const wgpu = wgpu_c.addModule("wgpu");
    wgpu.addObjectFile(wgpu_pkg.path("lib/libwgpu_native.a"));
    for ([_][]const u8{ "Metal", "QuartzCore", "Foundation", "CoreGraphics", "IOSurface" }) |f| wgpu.linkFramework(f, .{});

    // The platform layer: app, windows, input, menus, frame timing, GPU surface, web view.
    const platform = b.addModule("platform", .{
        .root_source_file = b.path("src/platform.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{
            .name = "wgpu",
            .module = wgpu,
        }},
    });
    for ([_][]const u8{ "AppKit", "WebKit", "QuartzCore", "CoreGraphics", "Security" }) |f| platform.linkFramework(f, .{});
    with_sdk(b, target, wgpu_c, &.{ wgpu, platform });

    // Our own-drawn UI, on PublrEngine: boxes, text, icons, and their frame on a GPU surface.
    const engine = b.dependency("publr_engine", .{
        .target = target,
        .optimize = optimize,
    });
    const ui = b.addModule("ui", .{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{
                .name = "platform",
                .module = platform,
            },
            .{
                .name = "publr_engine",
                .module = engine.module("publr_engine"),
            },
        },
    });
    const ui_tests = b.addTest(.{
        .root_module = ui,
    });
    // The tests read every Publr icon.
    ui.addImport("publr_icons", b.dependency("publr_icons", .{}).module("publr_icons"));
    const test_step = b.step("test", "Unit tests and tidy");
    test_step.dependOn(&b.addRunArtifact(ui_tests).step);

    // Publr's tidy, with only the options rule: optional parameters are one trailing
    // `options: Options` whose fields all have defaults.
    const tidy = b.addExecutable(.{
        .name = "tidy",
        .root_module = b.createModule(.{
            .root_source_file = b.path("../../publr/scripts/tidy.zig"),
            .target = b.graph.host,
            .optimize = .debug,
        }),
    });
    const run_tidy = b.addRunArtifact(tidy);
    run_tidy.addArgs(&.{ "--only=options", "build.zig", "src", "examples" });
    run_tidy.setCwd(b.path("."));
    run_tidy.has_side_effects = true;
    b.step("tidy", "Check the options rule").dependOn(&run_tidy.step);
    test_step.dependOn(&run_tidy.step);

    // `zig build uicheck`: the UI on the GPU against the CPU, and frame times.
    const uicheck = b.addExecutable(.{
        .name = "uicheck",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/uicheck.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{
                    .name = "platform",
                    .module = platform,
                },
                .{
                    .name = "ui",
                    .module = ui,
                },
                .{
                    .name = "publr_engine",
                    .module = engine.module("publr_engine"),
                },
            },
        }),
    });
    b.step("uicheck", "The UI on the GPU against the CPU, and frame times").dependOn(&b.addRunArtifact(uicheck).step);

    // `zig build demo`: a window with a GPU clear and input printed, to check the layer.
    const demo = b.addExecutable(.{
        .name = "platform-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/demo.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{
                    .name = "platform",
                    .module = platform,
                },
                .{
                    .name = "wgpu",
                    .module = wgpu,
                },
            },
        }),
    });
    b.installArtifact(demo);
    const run = b.addRunArtifact(demo);
    b.step("demo", "Run the demo window").dependOn(&run.step);

    // `zig build webgpu -- <address>`: whether the web view gets WebGPU (examples/webgpu.html).
    const webgpu = b.addExecutable(.{
        .name = "webgpu-check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/webgpu.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{
                    .name = "platform",
                    .module = platform,
                },
            },
        }),
    });
    const run_webgpu = b.addRunArtifact(webgpu);
    run_webgpu.addPassthruArgs();
    b.step("webgpu", "Whether the web view gets WebGPU").dependOn(&run_webgpu.step);
}

/// The `platform` and `ui` modules for a browser page.
fn add_web(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.Optimize) void {
    const platform = b.addModule("platform", .{
        .root_source_file = b.path("src/platform.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    const engine = b.dependency("publr_engine", .{
        .target = target,
        .optimize = optimize,
    });
    _ = b.addModule("ui", .{
        .root_source_file = b.path("src/ui/ui.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{
                .name = "platform",
                .module = platform,
            },
            .{
                .name = "publr_engine",
                .module = engine.module("publr_engine"),
            },
        },
    });
}

pub const BundleOptions = struct {
    version: []const u8 = "0.0.0",
    /// The oldest macOS it runs on (the display link needs 14).
    min_macos: []const u8 = "15.0",
    /// The app's icon, an `.icns` file; the system's blank one when null.
    icon: ?std.Build.LazyPath = null,
    /// URL schemes the app opens (`publr` for `publr://…` links), handed to `onOpenUrl`.
    url_schemes: []const []const u8 = &.{},
};

/// A macOS `.app` around `exe`, installed to `zig-out/<name>.app`: Info.plist, the
/// executable and, when given, the icon. `name` is the name people see ("Publr Desktop") and the bundle's folder name;
/// `id` is the reverse-DNS identifier ("app.publr.desktop"). Signing and notarising come
/// later, with releases.
pub fn addAppBundle(
    b: *std.Build,
    exe: *std.Build.Step.Compile,
    name: []const u8,
    id: []const u8,
    options: BundleOptions,
) *std.Build.Step {
    const files = b.addWriteFiles();
    // Local networking covers bare names and IPs only: local sites' admins are on
    // `admin.localhost:<port>`, plain http, so `localhost` and its subdomains are let in.
    const plist = files.add("Info.plist", b.fmt(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>CFBundleName</key><string>{[name]s}</string>
        \\  <key>CFBundleDisplayName</key><string>{[name]s}</string>
        \\  <key>CFBundleIdentifier</key><string>{[id]s}</string>
        \\  <key>CFBundleExecutable</key><string>{[exe]s}</string>
        \\  <key>CFBundlePackageType</key><string>APPL</string>
        \\  <key>CFBundleShortVersionString</key><string>{[version]s}</string>
        \\  <key>CFBundleVersion</key><string>{[version]s}</string>
        \\  <key>LSMinimumSystemVersion</key><string>{[min]s}</string>
        \\  <key>NSPrincipalClass</key><string>NSApplication</string>
        \\  <key>NSHighResolutionCapable</key><true/>
        \\  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
        \\  <key>NSAppTransportSecurity</key><dict>
        \\    <key>NSAllowsLocalNetworking</key><true/>
        \\    <key>NSExceptionDomains</key><dict>
        \\      <key>localhost</key><dict>
        \\        <key>NSIncludesSubdomains</key><true/>
        \\        <key>NSExceptionAllowsInsecureHTTPLoads</key><true/>
        \\      </dict>
        \\    </dict>
        \\  </dict>
        \\{[icon]s}{[schemes]s}</dict>
        \\</plist>
        \\
    , .{
        .name = name,
        .id = id,
        .exe = exe.name,
        .version = options.version,
        .min = options.min_macos,
        .icon = if (options.icon != null)
            "  <key>CFBundleIconFile</key><string>AppIcon</string>\n"
        else
            "",
        .schemes = url_types(b, id, options.url_schemes),
    }));
    const app_dir = b.fmt("{s}.app/Contents", .{name});
    const install_plist = b.addInstallFile(plist, b.fmt("{s}/Info.plist", .{app_dir}));
    const install_exe = b.addInstallArtifact(exe, .{
        .dest_dir = .{
            .override = .{
                .custom = b.fmt("{s}/MacOS", .{app_dir}),
            },
        },
    });
    const step = b.step("app", b.fmt("Build {s}.app in zig-out", .{name}));
    step.dependOn(&install_plist.step);
    step.dependOn(&install_exe.step);

    if (options.icon) |icon| {
        const install_icon = b.addInstallFile(icon, b.fmt("{s}/Resources/AppIcon.icns", .{app_dir}));

        step.dependOn(&install_icon.step);
    }

    return step;
}

/// The Info.plist entry that makes the app the one macOS opens `schemes` links with.
fn url_types(b: *std.Build, id: []const u8, schemes: []const []const u8) []const u8 {
    if (schemes.len == 0) return "";
    var list: std.ArrayList(u8) = .empty;
    for (schemes) |scheme| list.appendSlice(b.allocator, b.fmt("<string>{s}</string>", .{scheme})) catch @panic("OOM");
    return b.fmt(
        \\  <key>CFBundleURLTypes</key><array><dict>
        \\    <key>CFBundleURLName</key><string>{s}</string>
        \\    <key>CFBundleURLSchemes</key><array>{s}</array>
        \\  </dict></array>
        \\
    , .{ id, list.items });
}

/// A Mac build for a minimum macOS other than this Mac's own is not native to Zig, which then
/// leaves out the SDK: its frameworks, headers and libraries are added from Xcode's.
fn with_sdk(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    translate: *std.Build.Step.TranslateC,
    modules: []const *std.Build.Module,
) void {
    if (target.result.os.tag != .macos or target.query.isNativeOs()) {
        return;
    }

    const sdk = std.zig.system.darwin.getSdk(b.allocator, b.graph.io, &target.result) orelse
        @panic("the macOS SDK was not found: install Xcode or its command line tools");
    const frameworks = b.pathJoin(&.{ sdk, "System/Library/Frameworks" });
    const headers = b.pathJoin(&.{ sdk, "usr/include" });
    const libraries = b.pathJoin(&.{ sdk, "usr/lib" });

    translate.addSystemIncludePath(.{ .cwd_relative = headers });

    for (modules) |module| {
        module.addSystemFrameworkPath(.{ .cwd_relative = frameworks });
        module.addSystemIncludePath(.{ .cwd_relative = headers });
        module.addLibraryPath(.{ .cwd_relative = libraries });
    }
}
