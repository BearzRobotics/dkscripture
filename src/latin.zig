//! `fetch --latin`: saves the Latin source texts in `raw/latin/` in the data
//! directory. Nothing here is compiled into the program. See docs/spec.md.

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;
const db = @import("db.zig");
const parse = @import("parse.zig");
const downloader = @import("download.zig");
const Item = downloader.Item;
const download = downloader.download;

const vulgate_url = "https://ebible.org/Scriptures/latVUC_vpl.zip";
/// The Latin Roman Catechism as text, in Biblia Clerus (clerus.org).
const trent_base = "https://www.clerus.org/bibliaclerusonline/de/";
const trent_pages = [_][]const u8{
    "dqd.htm", "dqe.htm", "dqf.htm", "dqg.htm", "dqh.htm", "dqi.htm", "dqj.htm", "dqk.htm", "dql.htm",
    "dqm.htm", "dqn.htm", "dqo.htm", "dqp.htm", "dqq.htm", "dqr.htm", "dqs.htm", "dqt.htm", "dqu.htm",
    "dqv.htm", "dqw.htm", "dqx.htm", "dqy.htm", "dqz.htm", "dq0.htm", "dq1.htm", "dq2.htm", "dq3.htm",
};
const ccc_base = "https://www.vatican.va/archive/catechism_lt/";
const ccc_index = "index_lt.htm";

/// Checks against error pages and cut-off files.
fn isZip(body: []const u8) bool {
    // The "end of central directory" record is last, so it is missing from a
    // truncated archive.
    return std.mem.startsWith(u8, body, "PK\x03\x04") and std.mem.indexOf(u8, body, "PK\x05\x06") != null;
}

fn isTrentPage(body: []const u8) bool {
    return downloader.isWholeHtml(body) and std.mem.indexOf(u8, body, "Catechismus Romanus") != null;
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

// ------------------------------------------------- the Latin Trent rows

/// SHA-256 fingerprints of the excerpts checked against old printings (see
/// docs/spec.md). Only the fingerprints are kept here, not the text.
const verified_trent = @embedFile("latin_trent_verified.txt");

pub const TrentRequirements = struct {
    verified: []const u8 = verified_trent,
    /// Of the checked excerpts, the percentage the pages must still contain.
    percent_found: usize = 99,
};

const Fingerprint = [std.crypto.hash.sha2.Sha256.digest_length * 2]u8;

/// Of a `reference<TAB>text` line.
fn fingerprint(line: []const u8) Fingerprint {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(line, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

/// Append a Latin row for each candidate (`reference<TAB>text` line) whose
/// fingerprint was checked and which has a topic. Text that differs in any way
/// from what was checked is left out.
pub fn verifiedTrent(gpa: Allocator, rows: *std.ArrayList(u8), candidates: []const u8, verified: []const u8) !struct { found: usize, listed: usize, added: usize } {
    var wanted = std.StringHashMap(void).init(gpa);
    defer wanted.deinit();
    var list = std.mem.splitScalar(u8, verified, '\n');
    while (list.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \r");
        if (line.len == @sizeOf(Fingerprint)) try wanted.put(line, {});
    }
    const listed = wanted.count();

    var passed: std.ArrayList(u8) = .empty;
    defer passed.deinit(gpa);
    var found: usize = 0;
    var lines = std.mem.splitScalar(u8, candidates, '\n');
    while (lines.next()) |line| {
        // Removing it also stops a repeated excerpt being added twice.
        if (!wanted.remove(&fingerprint(line))) continue;
        found += 1;
        try passed.appendSlice(gpa, line);
        try passed.append(gpa, '\n');
    }
    var classifier = try db.Classifier.initLatin(gpa);
    defer classifier.deinit();
    const added = try db.addCandidates(gpa, &classifier, rows, "trent", passed.items);
    return .{ .found = found, .listed = listed, .added = added };
}

/// Read the downloaded pages and append the checked excerpts. All candidates are
/// also saved to `raw/latin/trent-candidates.tsv`, for checking new text.
pub fn addTrent(gpa: Allocator, io: Io, data: []const u8, rows: *std.ArrayList(u8), out: *Io.Writer, need: TrentRequirements) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try std.fmt.allocPrint(arena, "{s}/raw/latin/trent", .{data});
    var candidates: parse.Quotes = .empty;
    var seen = std.StringHashMap(void).init(arena);
    for (trent_pages) |name| {
        const page = try readPage(arena, io, "Latin Trent", dir, name, isTrentPage, out);
        // The wrong page under this name would quietly lose its quotes.
        if ((try seen.getOrPut(page)).found_existing) {
            try out.print("Latin Trent: page {s} repeats another page. Run `dkscripture fetch --latin -f`.\n", .{name});
            return error.IncompleteBuild;
        }
        try parse.romanCatechism(arena, page, &candidates);
    }
    const candidates_path = try std.fmt.allocPrint(arena, "{s}/raw/latin/trent-candidates.tsv", .{data});
    try Dir.cwd().writeFile(io, .{ .sub_path = candidates_path, .data = candidates.items });

    // `rows` belongs to the caller, so it must grow with the caller's allocator.
    const count = try verifiedTrent(gpa, rows, candidates.items, need.verified);
    if (count.found * 100 < count.listed * need.percent_found) {
        try out.print(
            "Latin Trent: only {d} of {d} checked excerpts were found; the website's text has changed.\n",
            .{ count.found, count.listed },
        );
        return error.IncompleteBuild;
    }
    try out.print("Latin Trent: {d} quotes ({d} of {d} checked excerpts found).\n", .{ count.added, count.found, count.listed });
}

// ----------------------------------------------------- the Latin CCC rows

/// What the Latin pages must yield before they are used. The Catechism has
/// 2865 paragraphs.
pub const CccRequirements = struct {
    paragraphs: usize = 2865,
    /// Of the English CCC quotes, the percentage that must find their Latin.
    percent_paired: usize = 90,
};

/// Append a Latin row to `rows` for each English CCC row whose paragraph is in
/// the Latin pages. The two editions share paragraph numbers, so the Latin row
/// takes the English id and topics. Returns the number added.
pub fn pairCcc(gpa: Allocator, rows: *std.ArrayList(u8), english: []const u8, latin_quotes: []const u8) !struct { paired: usize, english: usize } {
    var texts = std.StringHashMap([]const u8).init(gpa);
    defer texts.deinit();
    var quotes = std.mem.splitScalar(u8, latin_quotes, '\n');
    while (quotes.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const ref = line[0..tab]; // "CCE §27"
        try texts.put(ref[std.mem.indexOfScalar(u8, ref, ' ').? + 1 ..], line[tab + 1 ..]);
    }

    var paired: usize = 0;
    var total: usize = 0;
    var lines = std.mem.splitScalar(u8, english, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        const id = f.next() orelse continue;
        if (!std.mem.eql(u8, f.next() orelse continue, "ccc")) continue;
        const tags = f.next() orelse continue;
        const ref = f.next() orelse continue; // "CCC §27"
        const space = std.mem.indexOfScalar(u8, ref, ' ') orelse continue;
        total += 1;
        const paragraph = ref[space + 1 ..];
        const text = texts.get(paragraph) orelse continue;
        const row = try std.fmt.allocPrint(gpa, "{s}\tccc\t{s}\tCCE {s}\t{s}\n", .{ id, tags, paragraph, text });
        defer gpa.free(row);
        try rows.appendSlice(gpa, row);
        paired += 1;
    }
    return .{ .paired = paired, .english = total };
}

/// Read the downloaded Latin pages and append the CCC rows. Fails with
/// `error.IncompleteBuild` if a page is missing or damaged, or too little is
/// found; `out` says why. Without English CCC quotes there is nothing to pair
/// with, which `out` also says.
pub fn addCcc(gpa: Allocator, io: Io, data: []const u8, rows: *std.ArrayList(u8), english: []const u8, out: *Io.Writer, need: CccRequirements) !void {
    if (std.mem.indexOf(u8, english, "\tccc\t") == null) {
        try out.writeAll("Latin CCC: run `dkscripture fetch` first; it is matched to the English CCC.\n");
        return;
    }
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const dir = try std.fmt.allocPrint(arena, "{s}/raw/latin/ccc", .{data});
    const index = try readPage(arena, io, "Latin CCC", dir, ccc_index, isCccIndex, out);

    var found: parse.Quotes = .empty;
    var reader: parse.Ccc = .{ .latin = true };
    for (try cccPageNames(arena, index)) |name| {
        const page = try readPage(arena, io, "Latin CCC", dir, name, isCccPage, out);
        try reader.page(arena, page, &found);
    }
    if (reader.found < need.paragraphs) {
        try out.print("Latin CCC: found {d} paragraphs, expected at least {d}.\n", .{ reader.found, need.paragraphs });
        return error.IncompleteBuild;
    }
    // `rows` belongs to the caller, so it must grow with the caller's allocator.
    const count = try pairCcc(gpa, rows, english, found.items);
    if (count.paired * 100 < count.english * need.percent_paired) {
        try out.print("Latin CCC: only {d} of {d} quotes have Latin.\n", .{ count.paired, count.english });
        return error.IncompleteBuild;
    }
    try out.print("Latin CCC: {d} of {d} quotes.\n", .{ count.paired, count.english });
}

fn readPage(arena: Allocator, io: Io, source: []const u8, dir: []const u8, name: []const u8, check: *const fn ([]const u8) bool, out: *Io.Writer) ![]u8 {
    const p = try std.fmt.allocPrint(arena, "{s}/{s}", .{ dir, name });
    const body = Dir.cwd().readFileAlloc(io, p, arena, .limited(50_000_000)) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => {
            try out.print("{s}: page {s} is missing. Run `dkscripture fetch --latin`.\n", .{ source, name });
            return error.IncompleteBuild;
        },
    };
    if (!check(body)) {
        try out.print("{s}: page {s} is damaged. Run `dkscripture fetch --latin`.\n", .{ source, name });
        return error.IncompleteBuild;
    }
    return body;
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

    runner.note(
        \\Latin Roman Catechism (Biblia Clerus, clerus.org).
        \\  The text comes from a 1989 edition, which may have its own rights.
        \\  This download is for your own use; do not redistribute it.
        \\
    );
    const trent_dir = try std.fmt.allocPrint(arena, "{s}/trent", .{dir});
    try Dir.cwd().createDirPath(io, trent_dir);
    var trent_items: [trent_pages.len]Item = undefined;
    for (trent_pages, &trent_items) |name, *item| {
        item.* = .{ .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ trent_base, name }), .name = name, .check = isTrentPage };
    }
    _ = try download(gpa, io, trent_dir, &trent_items, force, runner);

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
    try testing.expect(isTrentPage("<html>Catechismus Romanus</HTML>\n"));
    try testing.expect(!isTrentPage("<html>Catechismus Romanus"));
    try testing.expect(!isTrentPage("<html>Service unavailable</html>"));
    try testing.expect(isCccIndex("<HTML><a href=\"p2_lt.htm\">x</a></HTML>\n"));
    try testing.expect(!isCccIndex("<html>no links</html>"));
    try testing.expect(isCccPage("<html>Catechismus catechism_lt</html>"));
    try testing.expect(!isCccPage("<html>Catechismus catechism_lt"));
    try testing.expect(!isCccPage("<html>Service unavailable</html>"));
}

const english_ccc = "e1\tccc\tlove\tCCC \u{a7}7\tEnglish seven.\n" ++
    "e2\tccc\thope\tCCC \u{a7}9\tEnglish nine.\n" ++
    "e3\tdr\thope\tJohn 3:16 (Douay-Rheims)\tNot the Catechism.\n";

test "latin ccc rows take the english id and topics" {
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    const count = try pairCcc(testing.allocator, &rows, english_ccc, "CCE \u{a7}7\tSeptem.\nCCE \u{a7}8\tOcto.\n");
    try testing.expectEqual(@as(usize, 1), count.paired);
    try testing.expectEqual(@as(usize, 2), count.english);
    try testing.expectEqualStrings("e1\tccc\tlove\tCCE \u{a7}7\tSeptem.\n", rows.items);
}

test "a damaged or incomplete latin ccc is refused" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tmp.dir.createDirPath(testing.io, "raw/latin/ccc");
    const text = "Haec sententia ficta est ut lector aliquid legendum habeat in hoc exemplo.";
    const index = "<html><a href=\"a_lt.htm\">a</a></html>";
    const page = "<html>catechismus <p><b>7</b> " ++ text ++ "</p><p><b>9</b> " ++ text ++ "</p></html>";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/ccc/index_lt.htm", .data = index });

    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    var log: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&log);
    const small: CccRequirements = .{ .paragraphs = 2, .percent_paired = 90 };
    const add = struct {
        fn call(d: []const u8, r: *std.ArrayList(u8), out: *Io.Writer, need: CccRequirements) !void {
            return addCcc(testing.allocator, testing.io, d, r, english_ccc, out, need);
        }
    }.call;

    // Missing page, then a cut-off one.
    try testing.expectError(error.IncompleteBuild, add(data, &rows, &w, small));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/ccc/a_lt.htm", .data = page[0 .. page.len - 7] });
    try testing.expectError(error.IncompleteBuild, add(data, &rows, &w, small));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/ccc/a_lt.htm", .data = page });
    try testing.expectError(error.IncompleteBuild, add(data, &rows, &w, .{ .paragraphs = 3 }));
    try testing.expectEqual(@as(usize, 0), rows.items.len);
    try add(data, &rows, &w, small);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, rows.items, "\tCCE "));

    // Without the English CCC there is nothing to match, which is not an error.
    w.end = 0;
    rows.clearRetainingCapacity();
    try addCcc(testing.allocator, testing.io, data, &rows, "x\tdr\tlove\tR\tt\n", &w, small);
    try testing.expectEqual(@as(usize, 0), rows.items.len);
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "dkscripture fetch") != null);
}

test "only checked latin trent text is kept" {
    const good = "Catechismus Romanus 100\tBeati misericordes, quoniam misericordiam consequentur.";
    const changed = "Catechismus Romanus 100\tBeati misericordes, quoniam misericordiam consequentnr.";
    const unlisted = "Catechismus Romanus 101\tOrare sine intermissione.";
    const no_topic = "Catechismus Romanus 102\tAbram habitavit ibi.";
    const verified = "# a note\n" ++ fingerprint(good) ++ "\r\n" ++ fingerprint(no_topic) ++ "\n";

    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    const count = try verifiedTrent(testing.allocator, &rows, changed ++ "\n" ++ good ++ "\n" ++ good ++ "\n" ++ unlisted ++ "\n" ++ no_topic ++ "\n", verified);
    try testing.expectEqual(@as(usize, 2), count.listed);
    try testing.expectEqual(@as(usize, 2), count.found);
    try testing.expectEqual(@as(usize, 1), count.added);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, rows.items, "\n"));
    try testing.expect(std.mem.indexOf(u8, rows.items, "\ttrent\tmercy\t" ++ good ++ "\n") != null);
}

test "latin trent needs every page and most checked excerpts" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tmp.dir.createDirPath(testing.io, "raw/latin/trent");
    for (trent_pages) |name| {
        var content: [96]u8 = undefined;
        const page = try std.fmt.bufPrint(&content, "<html>Catechismus Romanus<hr>{s}<hr></html>", .{name});
        var p: [64]u8 = undefined;
        try tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&p, "raw/latin/trent/{s}", .{name}), .data = page });
    }
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(testing.allocator);
    var log: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&log);

    try addTrent(testing.allocator, testing.io, data, &rows, &w, .{ .verified = "" });
    // A checked excerpt is no longer on the pages.
    const listed = fingerprint("gone");
    try testing.expectError(error.IncompleteBuild, addTrent(testing.allocator, testing.io, data, &rows, &w, .{ .verified = &listed }));
    // One page saved under another's name.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/trent/dqu.htm", .data = "<html>Catechismus Romanus<hr>dqt.htm<hr></html>" });
    try testing.expectError(error.IncompleteBuild, addTrent(testing.allocator, testing.io, data, &rows, &w, .{ .verified = "" }));
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "repeats another page") != null);
    // A damaged page, then a missing one.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/trent/dqu.htm", .data = "<html>Service unavailable</html>" });
    try testing.expectError(error.IncompleteBuild, addTrent(testing.allocator, testing.io, data, &rows, &w, .{ .verified = "" }));
    try tmp.dir.deleteFile(testing.io, "raw/latin/trent/dqu.htm");
    try testing.expectError(error.IncompleteBuild, addTrent(testing.allocator, testing.io, data, &rows, &w, .{ .verified = "" }));
}

test "latin trent allows only a few changed excerpts" {
    try testing.expectEqual(@as(usize, 99), (TrentRequirements{}).percent_found);
    try testing.expect(std.mem.count(u8, verified_trent, "\n") > 500);
}
