const std = @import("std");

const notice_sh =
    \\echo
    \\echo "dkscripture installed."
    \\if ! command -v dkscripture >/dev/null 2>&1; then
    \\  echo "NOTE: dkscripture is not on your PATH yet. If you installed with -p ~/.local,"
    \\  echo "add this to your shell startup file (bash: ~/.bashrc, zsh: ~/.zshrc):"
    \\  echo '  export PATH="$HOME/.local/bin:$PATH"'
    \\  echo
    \\fi
    \\rc="$HOME/.bashrc"
    \\hook='command -v dkscripture >/dev/null && dkscripture'
    \\if [ -f "$rc" ] && grep -qF "$hook" "$rc"; then
    \\  echo "Login hook already in $rc."
    \\else
    \\  printf '\n# dkscripture: show a quote at login\n%s\n' "$hook" >> "$rc" &&
    \\    echo "Added login hook to $rc. Run: source ~/.bashrc" ||
    \\    echo "Could not write $rc; add this line yourself: $hook"
    \\fi
    \\echo
    \\echo "Other shells: add the same line to ~/.zshrc (then: source ~/.zshrc),"
    \\echo "or for fish, to ~/.config/fish/config.fish as:"
    \\echo "  command -q dkscripture; and dkscripture"
    \\echo
;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.option(std.builtin.Optimize, "optimize", "Optimization mode (default: safe)") orelse .safe;

    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    // The finished quote database is built into the program, so nothing has to
    // be downloaded. `dkscripture fetch` can still rebuild it from newer sources.
    root.addAnonymousImport("quotes.tsv", .{ .root_source_file = b.path("data/quotes.tsv") });
    // Which words are printed in red (see parse.zig).
    root.addAnonymousImport("words_of_christ.tsv", .{ .root_source_file = b.path("data/words_of_christ.tsv") });
    // The Latin Bible, and how its verses pair with the English (vulgate.zig).
    root.addAnonymousImport("quotes-la.tsv", .{ .root_source_file = b.path("data/quotes-la.tsv") });
    // Fingerprints of the checked Latin Trent excerpts (see latin.zig).
    root.addAnonymousImport("latin_trent_verified.txt", .{ .root_source_file = b.path("data/latin_trent_verified.txt") });
    root.addAnonymousImport("vulgate_map.tsv", .{ .root_source_file = b.path("data/vulgate_map.tsv") });
    const exe = b.addExecutable(.{
        .name = "dkscripture",
        .root_module = root,
    });
    const install_exe = b.addInstallArtifact(exe, .{});
    b.getInstallStep().dependOn(&install_exe.step);

    // Opt-in: `zig build install-hook` installs, then adds the login hook to
    // ~/.bashrc (once) and prints setup notes for PATH and other shells. No
    // other step touches the home directory. POSIX sh only; not on Windows.
    if (b.graph.host.result.os.tag != .windows) {
        const notice = b.addSystemCommand(&.{ "sh", "-c", notice_sh });
        notice.has_side_effects = true;
        notice.stdio = .inherit;
        notice.step.dependOn(b.getInstallStep());
        b.step("install-hook", "Install and add the login hook to ~/.bashrc").dependOn(&notice.step);
    }

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    b.step("run", "Run dkscripture").dependOn(&run_cmd.step);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    const test_step = b.step("test", "Run unit and command-line tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);

    addCliTests(b, exe, test_step);
    if (b.graph.host.result.os.tag != .windows) addRedirectTest(b, exe, test_step);
    if (b.graph.host.result.os.tag == .linux) addOutputFailureTest(b, exe, test_step);
}

/// Help needs no home directory, and a full disk is reported.
fn addOutputFailureTest(b: *std.Build, exe: *std.Build.Step.Compile, step: *std.Build.Step) void {
    const script =
        \\env -i "$1" help >/dev/null || exit 10
        \\env -i "$1" where >/dev/null 2>&1; [ $? -eq 1 ] || exit 11
        \\for args in help "dr" topics; do
        \\  XDG_DATA_HOME=/dev/null/x "$1" $args >/dev/full 2>/dev/null; [ $? -eq 1 ] || exit 12
        \\done
        \\XDG_DATA_HOME=/dev/null/x "$1" dr 2>&1 >/dev/full | grep -q "could not write output" || exit 13
        \\XDG_DATA_HOME=/dev/null/x "$1" dr --no-color 2>&1 >/dev/null | grep -q "history .* was not saved" || exit 14
        \\echo ok
    ;
    const run = b.addSystemCommand(&.{ "sh", "-c", script, "sh" });
    run.addArtifactArg(exe);
    run.expectStdOutEqual("ok\n");
    step.dependOn(&run.step);
}

/// Output sent to a file must follow what is already there, not overwrite it.
fn addRedirectTest(b: *std.Build, exe: *std.Build.Step.Compile, step: *std.Build.Step) void {
    const run = b.addSystemCommand(&.{ "sh", "-c", "{ echo first; \"$1\" where; \"$1\" where; } > \"$2\" && cat \"$2\"", "sh" });
    run.addArtifactArg(exe);
    _ = run.addOutputFileArg("redirected.txt");
    run.setEnvironmentVariable("HOME", "/dev/null/dkscripture-test");
    run.setEnvironmentVariable("XDG_DATA_HOME", "/dev/null/dkscripture-test");
    const line = "/dev/null/dkscripture-test/dkscripture\n";
    run.expectStdOutEqual("first\n" ++ line ++ line);
    step.dependOn(&run.step);
}

/// Run the built program. It never sees the real HOME or data directory, and
/// this does not install anything.
fn cli(b: *std.Build, exe: *std.Build.Step.Compile, step: *std.Build.Step, args: []const []const u8, code: u8) *std.Build.Step.Run {
    const run = b.addRunArtifact(exe);
    run.addArgs(args);
    run.setEnvironmentVariable("HOME", "/dev/null/dkscripture-test");
    // Cannot be created, so the built-in database is used and nothing is written.
    run.setEnvironmentVariable("XDG_DATA_HOME", "/dev/null/dkscripture-test");
    run.expectExitCode(code);
    step.dependOn(&run.step);
    return run;
}

fn addCliTests(b: *std.Build, exe: *std.Build.Step.Compile, step: *std.Build.Step) void {
    cli(b, exe, step, &.{"help"}, 0).expectStdOutMatch("fetch --latin");
    cli(b, exe, step, &.{"where"}, 0).expectStdOutEqual("/dev/null/dkscripture-test/dkscripture\n");
    cli(b, exe, step, &.{"topics"}, 0).expectStdOutMatch("Mercy");
    cli(b, exe, step, &.{"bogus"}, 2).expectStdErrMatch("unknown argument 'bogus'");
    cli(b, exe, step, &.{"-t"}, 2).expectStdErrMatch("-t needs a topic");
    cli(b, exe, step, &.{ "-t", "nonsense" }, 2).expectStdErrMatch("unknown topic 'nonsense'");
    // A mistyped option must stop before anything is downloaded.
    cli(b, exe, step, &.{ "fetch", "--latn" }, 2).expectStdErrMatch("unknown fetch option '--latn'");

    cli(b, exe, step, &.{"--no-color"}, 0).expectStdOutMatch("\u{2014} ");
    const one = cli(b, exe, step, &.{ "dr", "--no-color", "-t", "mercy" }, 0);
    one.expectStdOutMatch("\u{271D} Mercy");
    one.expectStdOutMatch("(Douay-Rheims)");
    const all = cli(b, exe, step, &.{ "all", "--no-color", "--topic", "mercy" }, 0);
    all.expectStdOutMatch("(Douay-Rheims)");
    all.expectStdOutMatch("Catechism of the Council of Trent");
    // The CCC is not built in, so asking for it says how to get it.
    const hint = "No Catechism of the Catholic Church quotes yet. To get them, run: dkscripture fetch";
    all.expectStdOutMatch(hint);
    const mixed = cli(b, exe, step, &.{ "dr", "ccc", "--no-color" }, 0);
    mixed.expectStdOutMatch("(Douay-Rheims)");
    mixed.expectStdOutMatch(hint);
    cli(b, exe, step, &.{"ccc"}, 1).expectStdErrMatch(hint);
    cli(b, exe, step, &.{"topics"}, 0).expectStdOutMatch(hint);
    const latin = cli(b, exe, step, &.{ "--latin", "--no-color" }, 0);
    latin.expectStdOutMatch("(Vulgata Clementina)");
    const latin_topic = cli(b, exe, step, &.{ "dr", "--latin", "-t", "mercy", "--no-color" }, 0);
    latin_topic.expectStdOutMatch("\u{271D} Mercy");
    latin_topic.expectStdOutMatch("(Vulgata Clementina)");
    const latin_all = cli(b, exe, step, &.{ "all", "--latin", "--no-color" }, 0);
    latin_all.expectStdOutMatch("(Vulgata Clementina)");
    latin_all.expectStdOutMatch("No Catechism of the Council of Trent quotes in Latin yet.");
    latin_all.expectStdOutMatch("No Catechism of the Catholic Church quotes in Latin yet.");
    cli(b, exe, step, &.{ "--latin", "ccc" }, 1).expectStdErrMatch("dkscripture fetch --latin");
    // A failure leaves stdout empty, so a script cannot take it for a quote.
    cli(b, exe, step, &.{"bogus"}, 2).expectStdOutEqual("");
    for ([_][]const u8{ "help", "where", "topics", "build" }) |command| {
        cli(b, exe, step, &.{ command, "junk" }, 2).expectStdErrMatch("takes no other arguments");
    }
    // Building without any downloaded source fails.
    cli(b, exe, step, &.{"build"}, 1).expectStdErrMatch("The database was not changed.");
    cli(b, exe, step, &.{ "dr", "--color" }, 0).expectStdOutMatch("\x1b[");
}
