//! Reliable downloading with curl.
//!
//! Every file is written to `<name>.part`, checked, and only then renamed, so a
//! partial or wrong file never appears under its final name and a good copy is
//! only replaced by another good one. Files already there are checked too: a
//! damaged one is downloaded again. Only what is still missing is retried.

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;

const part_suffix = ".part";
const attempts = 3;
const max_file = 50_000_000;

pub const Item = struct {
    url: []const u8,
    /// Another place to get the same file; used on every second attempt.
    mirror: ?[]const u8 = null,
    /// File name inside the download directory.
    name: []const u8,
    /// Is this the whole of the expected file? Guards against error pages and
    /// cut-off transfers.
    check: *const fn (body: []const u8) bool,
};

/// True for a complete web page: the closing tag is the last thing in it.
pub fn isWholeHtml(body: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(std.mem.trimEnd(u8, body, " \t\r\n\x00"), "</html>");
}

pub fn startsLikeMarkup(body: []const u8) bool {
    const t = std.mem.trimStart(u8, body, " \t\r\n");
    return t.len > 0 and t[0] == '<';
}

/// The curl command for `items`, each saved to `<dir>/<name>.part`. All
/// strings are allocated in `arena`.
fn curlArgs(arena: Allocator, dir: []const u8, items: []const Item, use_mirror: bool) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        "curl",              "-fsSL",
        "--retry",           "2",
        // A busy server may ask curl to wait for hours (Gutenberg has sent
        // "Retry-After: 21600"). This makes curl give up instead of sleeping.
        "--retry-max-time",  "60",
        "--proto",           "=https",
        "--proto-redir",     "=https",
        "--connect-timeout", "30",
        // A server can accept the connection and then send nothing. Give up on
        // under 1 KB/s for 30 seconds, so a mirror gets its turn quickly.
        "--speed-limit",     "1000",
        "--speed-time",      "30",
        "--max-time",        "600",
        "--max-filesize",    std.fmt.comptimePrint("{d}", .{max_file}),
        "-A",                "dkscripture/0.1 (personal local copy)",
    });
    for (items) |item| {
        try argv.append(arena, if (use_mirror) item.mirror orelse item.url else item.url);
        try argv.append(arena, "-o");
        try argv.append(arena, try std.fmt.allocPrint(arena, "{s}/{s}" ++ part_suffix, .{ dir, item.name }));
    }
    return argv.items;
}

/// Is there a file at `p` that passes `check`?
fn isValidFile(gpa: Allocator, io: Io, p: []const u8, check: *const fn ([]const u8) bool) !bool {
    const body = Dir.cwd().readFileAlloc(io, p, gpa, .limited(max_file)) catch |e| switch (e) {
        error.FileNotFound, error.StreamTooLong => return false,
        else => return e,
    };
    defer gpa.free(body);
    return check(body);
}

fn removeParts(arena: Allocator, io: Io, dir: []const u8, items: []const Item) !void {
    for (items) |item| {
        const part = try std.fmt.allocPrint(arena, "{s}/{s}" ++ part_suffix, .{ dir, item.name });
        Dir.cwd().deleteFile(io, part) catch {};
    }
}

/// Download into `dir` the items that are missing or damaged (all of them with
/// `force`). Returns the number saved, or an error if any could not be had; the
/// good ones are kept, so running again only fetches the rest.
/// `runner.run(argv)` runs curl and `runner.note(text)` reports progress.
pub fn download(gpa: Allocator, io: Io, dir: []const u8, items: []const Item, force: bool, runner: anytype) !usize {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var todo: std.ArrayList(Item) = .empty;
    for (items) |item| {
        const final = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, item.name });
        if (force or !try isValidFile(gpa, io, final, item.check)) try todo.append(arena, item);
    }
    const wanted = todo.items.len;
    if (wanted == 0) return 0;
    defer removeParts(arena, io, dir, items) catch {};

    var curl_failed = false;
    for (0..attempts) |attempt| {
        try removeParts(arena, io, dir, todo.items);
        if (attempt > 0) runner.note("  that did not work; trying again...\n");
        curl_failed = false;
        runner.run(try curlArgs(arena, dir, todo.items, attempt % 2 == 1)) catch {
            curl_failed = true;
        };

        // curl's status describes the whole run. For one file, a failure means
        // that file cannot be trusted. For several, each is judged by its
        // check, which for web pages requires the closing tag.
        const distrust = curl_failed and todo.items.len == 1;
        var left: usize = 0;
        for (todo.items) |item| {
            const final = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, item.name });
            const part = try std.fmt.allocPrint(arena, "{s}" ++ part_suffix, .{final});
            if (!distrust and try isValidFile(gpa, io, part, item.check)) {
                try Dir.rename(Dir.cwd(), part, Dir.cwd(), final, io);
            } else {
                todo.items[left] = item;
                left += 1;
            }
        }
        todo.shrinkRetainingCapacity(left);
        if (left == 0) return wanted;
    }

    std.log.warn("{d} of {d} files could not be downloaded correctly, for example {s}", .{ todo.items.len, wanted, todo.items[0].url });
    return if (curl_failed) error.DownloadFailed else error.InvalidDownload;
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

fn isGood(body: []const u8) bool {
    return std.mem.startsWith(u8, body, "good");
}

/// Stands in for curl. `replies` has one entry per attempt: the bodies written
/// to the `-o` targets in order (null writes nothing), and whether curl fails.
const Reply = struct { bodies: []const ?[]const u8, fail: bool = false };

const FakeCurl = struct {
    replies: []const Reply,
    calls: usize = 0,
    /// The URLs asked for, one space-separated line per attempt.
    asked: [512]u8 = undefined,
    asked_len: usize = 0,

    fn note(_: *FakeCurl, _: []const u8) void {}

    fn run(f: *FakeCurl, argv: []const []const u8) !void {
        const reply = f.replies[@min(f.calls, f.replies.len - 1)];
        f.calls += 1;
        var n: usize = 0;
        for (argv, 0..) |a, i| {
            if (!std.mem.eql(u8, a, "-o")) continue;
            for ([_][]const u8{ argv[i - 1], " " }) |s| {
                @memcpy(f.asked[f.asked_len..][0..s.len], s);
                f.asked_len += s.len;
            }
            if (reply.bodies[n]) |body| try Dir.cwd().writeFile(testing.io, .{ .sub_path = argv[i + 1], .data = body });
            n += 1;
        }
        f.asked[f.asked_len] = '\n';
        f.asked_len += 1;
        if (reply.fail) return error.DownloadFailed;
    }
};

const two = [_]Item{
    .{ .url = "u/a", .name = "a", .check = isGood },
    .{ .url = "u/b", .mirror = "m/b", .name = "b", .check = isGood },
};

const TestDir = struct {
    tmp: testing.TmpDir,
    buf: [128]u8 = undefined,

    fn init() TestDir {
        return .{ .tmp = testing.tmpDir(.{}) };
    }

    fn path(t: *TestDir) ![]const u8 {
        return std.fmt.bufPrint(&t.buf, ".zig-cache/tmp/{s}", .{t.tmp.sub_path});
    }

    fn put(t: *TestDir, name: []const u8, data: []const u8) !void {
        try t.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
    }

    fn expect(t: *TestDir, name: []const u8, want: []const u8) !void {
        const got = try t.tmp.dir.readFileAlloc(testing.io, name, testing.allocator, .limited(1024));
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }

    fn expectMissing(t: *TestDir, name: []const u8) !void {
        try testing.expectError(error.FileNotFound, t.tmp.dir.access(testing.io, name, .{}));
    }
};

/// Run a download that is expected to fail, without printing its warning.
fn expectFailure(want: anyerror, dir: []const u8, items: []const Item, force: bool, curl: *FakeCurl) !void {
    const level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = level;
    try testing.expectError(want, download(testing.allocator, testing.io, dir, items, force, curl));
}

test "curl is restricted and writes to .part files" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const joined = try std.mem.join(arena.allocator(), " ", try curlArgs(arena.allocator(), "d", &two, false));
    for ([_][]const u8{
        "-fsSL",          "--proto =https",          "--proto-redir =https", "--connect-timeout 30", "--retry-max-time 60", "--speed-limit 1000", "--speed-time 30",
        "--max-time 600", "--max-filesize 50000000", "u/a -o d/a.part",      "u/b -o d/b.part",
    }) |want| try testing.expect(std.mem.indexOf(u8, joined, want) != null);
}

test "good files are saved, and skipped next time" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    var curl: FakeCurl = .{ .replies = &.{.{ .bodies = &.{ "good a", "good b" } }} };
    try testing.expectEqual(@as(usize, 2), try download(testing.allocator, testing.io, try t.path(), &two, false, &curl));
    try t.expect("a", "good a");
    try t.expect("b", "good b");
    try t.expectMissing("a.part");
    try testing.expectEqual(@as(usize, 0), try download(testing.allocator, testing.io, try t.path(), &two, false, &curl));
    try testing.expectEqual(@as(usize, 1), curl.calls);
}

test "a damaged cached file is downloaded again" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    try t.put("a", "good a");
    try t.put("b", "cut off");
    var curl: FakeCurl = .{ .replies = &.{.{ .bodies = &.{"good b"} }} };
    try testing.expectEqual(@as(usize, 1), try download(testing.allocator, testing.io, try t.path(), &two, false, &curl));
    try t.expect("b", "good b");
    try testing.expectEqualStrings("u/b \n", curl.asked[0..curl.asked_len]);
}

test "only what failed is retried, using the mirror" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    var curl: FakeCurl = .{ .replies = &.{
        .{ .bodies = &.{ "good a", "<error>" }, .fail = true },
        .{ .bodies = &.{"good b"} },
    } };
    try testing.expectEqual(@as(usize, 2), try download(testing.allocator, testing.io, try t.path(), &two, false, &curl));
    try t.expect("b", "good b");
    try testing.expectEqualStrings("u/a u/b \nm/b \n", curl.asked[0..curl.asked_len]);
}

test "when a file cannot be had, good files are kept and nothing partial" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    try t.put("b", "good old b");
    var curl: FakeCurl = .{ .replies = &.{
        .{ .bodies = &.{ "good a", "half" }, .fail = true },
        .{ .bodies = &.{null}, .fail = true },
    } };
    try expectFailure(error.DownloadFailed, try t.path(), &two, true, &curl);
    try testing.expectEqual(@as(usize, attempts), curl.calls);
    try t.expect("a", "good a");
    try t.expect("b", "good old b");
    try t.expectMissing("a.part");
    try t.expectMissing("b.part");
}

test "a single file is rejected when curl fails, even if it looks right" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    var curl: FakeCurl = .{ .replies = &.{.{ .bodies = &.{"good but cut off"}, .fail = true }} };
    try expectFailure(error.DownloadFailed, try t.path(), two[0..1], false, &curl);
    try t.expectMissing("a");
    try t.expectMissing("a.part");
}

test "error pages are never saved" {
    var t = TestDir.init();
    defer t.tmp.cleanup();
    var curl: FakeCurl = .{ .replies = &.{.{ .bodies = &.{"<html>Service unavailable</html>"} }} };
    try expectFailure(error.InvalidDownload, try t.path(), two[0..1], false, &curl);
    try t.expectMissing("a");
}

test "a whole web page ends with its closing tag" {
    try testing.expect(isWholeHtml("<html>x</HTML>\r\n"));
    try testing.expect(!isWholeHtml("<html>x</html> then more, cut off"));
    try testing.expect(!isWholeHtml("<html>x"));
}
