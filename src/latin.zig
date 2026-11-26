//! `fetch --latin`: saves the Latin source texts in `raw/latin/` in the data
//! directory. Nothing here is compiled into the program. See docs/spec.md.

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;
const downloader = @import("download.zig");
const Item = downloader.Item;
const download = downloader.download;

const vulgate_url = "https://ebible.org/Scriptures/latVUC_vpl.zip";
const trent_url = "https://archive.org/download/bub_gb_Ay1MAAAAYAAJ/bub_gb_Ay1MAAAAYAAJ_djvu.txt";
const ccc_base = "https://www.vatican.va/archive/catechism_lt/";
const ccc_index = "index_lt.htm";

/// Checks against error pages and cut-off files.
fn isZip(body: []const u8) bool {
    // The "end of central directory" record is last, so it is missing from a
    // truncated archive.
    return std.mem.startsWith(u8, body, "PK\x03\x04") and std.mem.indexOf(u8, body, "PK\x05\x06") != null;
}

fn isTrentText(body: []const u8) bool {
    return body.len >= 1_200_000 and !downloader.startsLikeMarkup(body) and
        std.mem.indexOf(u8, body, "PAROCHOS") != null;
}

fn isCccIndex(body: []const u8) bool {
    return downloader.isWholeHtml(body) and hasPageLink(body);
}

fn isCccPage(body: []const u8) bool {
    return downloader.isWholeHtml(body) and std.ascii.findIgnoreCase(body, "catechism") != null;
}

/// Walks the `href="..."` values of `html` that name a Latin Catechism page.
const PageLinks = struct {
    html: []const u8,
    pos: usize = 0,

    fn next(it: *PageLinks) ?[]const u8 {
        const attr = "href=\"";
        while (std.mem.indexOfPos(u8, it.html, it.pos, attr)) |i| {
            const start = i + attr.len;
            const end = std.mem.indexOfScalarPos(u8, it.html, start, '"') orelse return null;
            it.pos = end + 1;
            if (pageName(it.html[start..end])) |name| return name;
        }
        return null;
    }
};

/// The file name if `href` is a page of the Latin Catechism. Only plain names
/// are accepted, so a link can never point outside the download directory or at
/// another site.
fn pageName(href: []const u8) ?[]const u8 {
    var s = href[0 .. std.mem.indexOfScalar(u8, href, '#') orelse href.len];
    for ([_][]const u8{ "https://www.vatican.va/archive/catechism_lt/", "http://www.vatican.va/archive/catechism_lt/" }) |prefix| {
        if (std.mem.startsWith(u8, s, prefix)) s = s[prefix.len..];
    }
    const ext = "_lt.htm";
    if (!std.mem.endsWith(u8, s, ext) or s.len == ext.len) return null;
    if (std.mem.eql(u8, s, ccc_index)) return null;
    for (s[0 .. s.len - ".htm".len]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return null;
    }
    return s;
}

fn hasPageLink(html: []const u8) bool {
    var it: PageLinks = .{ .html = html };
    return it.next() != null;
}

/// Page names linked from the index, without duplicates. The names point into
/// `index_html`.
pub fn cccPageNames(gpa: Allocator, index_html: []const u8) ![][]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(gpa);
    var it: PageLinks = .{ .html = index_html };
    next: while (it.next()) |name| {
        for (names.items) |n| {
            if (std.mem.eql(u8, n, name)) continue :next;
        }
        try names.append(gpa, name);
    }
    return names.toOwnedSlice(gpa);
}

/// Save the Vulgate, the Latin Roman Catechism and the Latin CCC under
/// `<data>/raw/latin/`.
pub fn fetch(gpa: Allocator, io: Io, data: []const u8, force: bool, runner: anytype) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try std.fmt.allocPrint(arena, "{s}/raw/latin", .{data});
    const ccc_dir = try std.fmt.allocPrint(arena, "{s}/ccc", .{dir});
    try Dir.cwd().createDirPath(io, ccc_dir);

    runner.note("Latin Bible: Clementine Vulgate (eBible.org, public domain)...\n");
    _ = try download(gpa, io, dir, &.{
        .{ .url = vulgate_url, .name = "vulgate.zip", .check = isZip },
    }, force, runner);

    runner.note("Latin Roman Catechism: 1851 printing, scanned text (archive.org)...\n");
    _ = try download(gpa, io, dir, &.{
        .{ .url = trent_url, .name = "trent.txt", .check = isTrentText },
    }, force, runner);

    runner.note(
        \\Latin Catechism of the Catholic Church (vatican.va).
        \\  Copyright Libreria Editrice Vaticana: this copy is not public domain.
        \\  Do not redistribute it without permission.
        \\
    );
    _ = try download(gpa, io, ccc_dir, &.{
        .{ .url = ccc_base ++ ccc_index, .name = ccc_index, .check = isCccIndex },
    }, force, runner);

    const index_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ ccc_dir, ccc_index });
    const index = try Dir.cwd().readFileAlloc(io, index_path, arena, .limited(50_000_000));
    const names = try cccPageNames(arena, index);
    const pages = try arena.alloc(Item, names.len);
    for (names, pages) |name, *page| {
        page.* = .{ .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ ccc_base, name }), .name = name, .check = isCccPage };
    }
    _ = try download(gpa, io, ccc_dir, pages, force, runner);
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

test "latin: page links are limited to plain Latin Catechism names" {
    const html =
        \\<a href="p1s1c1_lt.htm#I">a</a> <a href="p1s1c1_lt.htm">dup</a>
        \\<a href="http://www.vatican.va/archive/catechism_lt/prologue_lt.htm">b</a>
        \\<a href="index_lt.htm">self</a> <a href="../x_lt.htm">up</a>
        \\<a href="a/b_lt.htm">dir</a> <a href="https://evil.example/x_lt.htm">other</a>
        \\<a href="latin_index.html">no</a> <a href="_lt.htm">empty</a>
    ;
    const names = try cccPageNames(testing.allocator, html);
    defer testing.allocator.free(names);
    try testing.expectEqual(@as(usize, 2), names.len);
    try testing.expectEqualStrings("p1s1c1_lt.htm", names[0]);
    try testing.expectEqualStrings("prologue_lt.htm", names[1]);
}

test "latin: wrong or cut-off downloads are recognised" {
    try testing.expect(isZip("PK\x03\x04 data PK\x05\x06"));
    try testing.expect(!isZip("PK\x03\x04 cut off"));
    try testing.expect(!isZip("<html>Service unavailable</html>"));
    const trent = try testing.allocator.alloc(u8, 1_200_000);
    defer testing.allocator.free(trent);
    @memset(trent, ' ');
    @memcpy(trent[100..108], "PAROCHOS");
    try testing.expect(isTrentText(trent));
    try testing.expect(!isTrentText(trent[0 .. trent.len - 1]));
    try testing.expect(!isTrentText("PAROCHOS"));
    try testing.expect(isCccIndex("<HTML><a href=\"p2_lt.htm\">x</a></HTML>\n"));
    try testing.expect(!isCccIndex("<html>no links</html>"));
    try testing.expect(isCccPage("<html>Catechismus catechism_lt</html>"));
    try testing.expect(!isCccPage("<html>Catechismus catechism_lt"));
    try testing.expect(!isCccPage("<html>Service unavailable</html>"));
}
