const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const parse = @import("parse.zig");
const db = @import("db.zig");
const latin = @import("latin.zig");
const vulgate = @import("vulgate.zig");
const downloader = @import("download.zig");

const Allocator = std.mem.Allocator;

/// A quote source. Built-in ones are extracted by parse.zig. To add saints /
/// Church Fathers later: put a `fathers.tsv` (lines of `reference<TAB>text`)
/// in the data directory, uncomment the `fathers` line, and run
/// `dkscripture build` - the topic tagging then applies to it automatically.
const Source = struct {
    id: []const u8,
    name: []const u8,
    kind: enum { dr, trent, ccc, custom },
    /// Relative chance of being picked when no source is named.
    weight: usize = 1,
    /// `build` refuses to save a database with fewer quotes than this from
    /// the source: the download or the text is then incomplete or wrong.
    min_kept: usize = 0,
};

const sources = [_]Source{
    .{ .id = "dr", .name = "Douay-Rheims Bible", .kind = .dr, .weight = 2, .min_kept = 9600 },
    .{ .id = "trent", .name = "Catechism of the Council of Trent", .kind = .trent, .min_kept = 190 },
    .{ .id = "ccc", .name = "Catechism of the Catholic Church", .kind = .ccc, .min_kept = 1750 },
    // .{ .id = "fathers", .name = "Church Fathers", .kind = .custom },
    // .{ .id = "saints", .name = "Saints", .kind = .custom },
};

/// What the sources must yield before `build` saves anything.
const Requirements = struct {
    /// Quotes kept from each source, in the order of `sources`.
    quotes: [sources.len]usize,
    bible_books: usize,
    /// Numbered paragraphs found in the CCC, which has 2865.
    ccc_paragraphs: usize,
    /// Require the Bible and Trent files to pass the download checks, which
    /// catch files cut off late enough to still give enough quotes.
    whole_files: bool = true,
};

const required: Requirements = .{
    .quotes = blk: {
        var min: [sources.len]usize = undefined;
        for (sources, &min) |s, *m| m.* = s.min_kept;
        break :blk min;
    },
    .bible_books = 73,
    .ccc_paragraphs = 2865,
};

/// The finished databases, compiled in (see build.zig).
const embedded_quotes = @embedFile("quotes.tsv");
const embedded_latin = @embedFile("quotes-la.tsv");

const Language = enum {
    english,
    latin,

    fn fileName(l: Language) []const u8 {
        return switch (l) {
            .english => "quotes.tsv",
            .latin => "quotes-la.tsv",
        };
    }

    fn builtIn(l: Language) []const u8 {
        return switch (l) {
            .english => embedded_quotes,
            .latin => embedded_latin,
        };
    }
};

const dr_url = "https://www.gutenberg.org/cache/epub/1581/pg1581.txt";
/// Project Gutenberg's own mirror, for when the main site is unavailable.
const dr_mirror = "https://gutenberg.pglaf.org/cache/epub/1581/pg1581.txt";
const trent_url = "https://archive.org/download/catechismofcounc0000cath/catechismofcounc0000cath_djvu.txt";
const ccc_base = "https://www.vatican.va/archive/ENG0015/";

const recent_limit = 500;
const red = "\x1b[31m";
const dim = "\x1b[2m";
const bold = "\x1b[1m";
const reset = "\x1b[0m";

const usage =
    \\dkscripture - quotes from the Douay-Rheims Bible, the Catechism of the
    \\Council of Trent and the Catechism of the Catholic Church.
    \\
    \\Usage:
    \\  dkscripture                    one random quote
    \\  dkscripture dr ccc             one quote from each named source, on a
    \\                                 shared random topic (dr | trent | ccc)
    \\  dkscripture all                one quote from every source, same topic
    \\  dkscripture -t mercy [sources] choose the topic yourself
    \\  dkscripture topics             list topics and how many quotes each has
    \\  dkscripture fetch [-f]         download the source texts and rebuild the
    \\                                 database. The Bible and Trent are built in;
    \\                                 the Catechism of the Catholic Church needs this
    \\  dkscripture --latin [...]      show the Bible in Latin (the catechisms are
    \\                                 not available in Latin yet)
    \\  dkscripture fetch --latin [-f] download the Latin source texts and rebuild
    \\                                 the Latin Bible (optional: it is built in)
    \\  dkscripture build              rebuild the quote database from saved sources
    \\  dkscripture where              show where the data is stored
    \\
    \\  --no-color / --color           words of Christ are red when on a terminal
    \\
    \\Recently shown quotes are remembered and not repeated.
    \\Show a quote at every login by adding this to ~/.bashrc or ~/.zshrc:
    \\  command -v dkscripture >/dev/null && dkscripture
    \\
;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    var out_buf: [4096]u8 = undefined;
    // Streaming, so output goes where the file position is. The default writes
    // at positions counted from 0, over whatever is already in a redirected file.
    var stdout = Io.File.stdout().writerStreaming(io, &out_buf);
    const out = &stdout.interface;
    defer out.flush() catch {};

    const data = try dataDir(init, init.arena.allocator());
    const cmd: []const u8 = if (args.len > 1) args[1] else "";

    if (eql(cmd, "help") or eql(cmd, "-h") or eql(cmd, "--help")) {
        try out.writeAll(usage);
    } else if (eql(cmd, "where")) {
        try out.print("{s}\n", .{data});
    } else if (eql(cmd, "fetch")) {
        var bad: []const u8 = "";
        const opts = parseFetchArgs(args[2..], &bad) catch
            fail(out, "unknown fetch option '{s}'\n\n{s}", .{ bad, usage });
        try out.flush();
        if (opts.latin) {
            latin.fetch(gpa, io, data, opts.force, CurlRunner{ .gpa = gpa, .io = io }) catch |e| {
                // The Bible comes first, so it may be there even if a
                // catechism could not be downloaded.
                if (fileExists(gpa, io, data, "raw/latin/vulgate.zip")) try buildLatin(gpa, io, data, out);
                return downloadFailed(out, e);
            };
            try out.print("Saved to {s}/raw/latin\n", .{data});
            try buildLatin(gpa, io, data, out);
        } else {
            fetch(gpa, io, data, opts.force, CurlRunner{ .gpa = gpa, .io = io }) catch |e|
                return downloadFailed(out, e);
            try buildCommand(gpa, io, data, out);
        }
    } else if (eql(cmd, "build")) {
        try buildCommand(gpa, io, data, out);
    } else if (eql(cmd, "topics")) {
        try listTopics(gpa, io, data, out);
    } else {
        try quoteCommand(init, args[1..], data, out);
    }
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

const FetchOptions = struct { force: bool = false, latin: bool = false };

/// The options after `fetch`. An unknown one is stored in `bad`.
fn parseFetchArgs(args: []const [:0]const u8, bad: *[]const u8) error{UnknownOption}!FetchOptions {
    var o: FetchOptions = .{};
    for (args) |a| {
        if (eql(a, "-f") or eql(a, "--force")) {
            o.force = true;
        } else if (eql(a, "--latin")) {
            o.latin = true;
        } else {
            bad.* = a;
            return error.UnknownOption;
        }
    }
    return o;
}

fn downloadFailed(out: *Io.Writer, e: anyerror) anyerror {
    switch (e) {
        error.DownloadFailed, error.InvalidDownload => fail(
            out,
            "The download is not complete. Nothing damaged was saved and your database was not changed.\n" ++
                "Run the same command again to get the rest.\n",
            .{},
        ),
        else => return e,
    }
}

fn fail(out: *Io.Writer, comptime fmt: []const u8, args: anytype) noreturn {
    out.print(fmt, args) catch {};
    out.flush() catch {};
    std.process.exit(2);
}

fn firstRunHint(out: *Io.Writer) !void {
    try out.writeAll("No quotes found. Run `dkscripture fetch` to download the sources and build them.\n");
}

fn dataDir(init: std.process.Init, arena: Allocator) ![]const u8 {
    if (init.environ_map.get("XDG_DATA_HOME")) |x| if (x.len > 0)
        return std.fmt.allocPrint(arena, "{s}/dkscripture", .{x});
    const home = init.environ_map.get("HOME") orelse return error.NoHomeDirectory;
    return std.fmt.allocPrint(arena, "{s}/.local/share/dkscripture", .{home});
}

fn randomBelow(io: Io, n: usize) usize {
    var b: [8]u8 = undefined;
    io.random(&b);
    return @intCast(std.mem.readInt(u64, &b, .little) % n);
}

fn path(gpa: Allocator, data: []const u8, parts: []const []const u8) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(gpa);
    try list.appendSlice(gpa, data);
    for (parts) |p| {
        try list.append(gpa, '/');
        try list.appendSlice(gpa, p);
    }
    return list.toOwnedSlice(gpa);
}

fn readAll(gpa: Allocator, io: Io, p: []const u8) ![]u8 {
    return Dir.cwd().readFileAlloc(io, p, gpa, .limited(256 * 1024 * 1024));
}

fn writeAll(io: Io, p: []const u8, data: []const u8) !void {
    try Dir.cwd().writeFile(io, .{ .sub_path = p, .data = data });
}

// ----------------------------------------------------------- the database

const Entry = struct {
    id: []const u8,
    source: usize, // index into `sources`
    tmask: u64, // bit per topic
    topics: []const u8,
    ref: []const u8,
    text: []const u8,
};

const Db = struct {
    body: []u8,
    entries: []Entry,

    fn deinit(d: *Db, gpa: Allocator) void {
        gpa.free(d.entries);
        gpa.free(d.body);
    }
};

fn sourceIndex(id: []const u8) ?usize {
    for (sources, 0..) |s, i| {
        if (eql(s.id, id)) return i;
    }
    return null;
}

fn isCurrentDatabase(body: []const u8) bool {
    const first = body[0 .. std.mem.indexOfScalar(u8, body, '\n') orelse body.len];
    return eql(first, db.header);
}

fn loadDb(gpa: Allocator, io: Io, data: []const u8, language: Language) !Db {
    const p = try path(gpa, data, &.{language.fileName()});
    defer gpa.free(p);
    // A database the user built with `fetch`/`build` wins; otherwise the one
    // compiled into the program is used.
    var from_user = true;
    var body = readAll(gpa, io, p) catch blk: {
        from_user = false;
        break :blk try gpa.dupe(u8, language.builtIn());
    };
    errdefer gpa.free(body);
    // One written by another version would bring back mistakes since fixed.
    if (from_user and !isCurrentDatabase(body)) {
        std.log.warn(
            "not using {s}: it is empty or was made by another version. " ++
                "Run `dkscripture build` to update it (or `dkscripture fetch` if that asks for sources).",
            .{p},
        );
        const builtin_copy = try gpa.dupe(u8, language.builtIn());
        gpa.free(body);
        body = builtin_copy;
    }

    var list: std.ArrayList(Entry) = .empty;
    errdefer list.deinit(gpa);
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const id = f.next() orelse continue;
        const src = sourceIndex(f.next() orelse continue) orelse continue;
        const tags = f.next() orelse continue;
        const ref = f.next() orelse continue;
        const text = f.rest();
        var mask: u64 = 0;
        var tt = std.mem.splitScalar(u8, tags, ',');
        while (tt.next()) |slug| {
            if (db.topicIndex(slug)) |i| mask |= @as(u64, 1) << @intCast(i);
        }
        try list.append(gpa, .{ .id = id, .source = src, .tmask = mask, .topics = tags, .ref = ref, .text = text });
    }
    return .{ .body = body, .entries = try list.toOwnedSlice(gpa) };
}

// -------------------------------------------------------- recent history

fn loadRecent(gpa: Allocator, io: Io, data: []const u8) ![]u8 {
    const p = try path(gpa, data, &.{"recent.txt"});
    defer gpa.free(p);
    return readAll(gpa, io, p) catch gpa.dupe(u8, "");
}

fn isRecent(recent: []const u8, id: []const u8) bool {
    var it = std.mem.splitScalar(u8, recent, '\n');
    while (it.next()) |r| {
        if (eql(r, id)) return true;
    }
    return false;
}

/// Append `ids` to the history, keeping only the newest `recent_limit`.
fn saveRecent(gpa: Allocator, io: Io, data: []const u8, old: []const u8, ids: []const []const u8) !void {
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    try all.appendSlice(gpa, old);
    for (ids) |id| {
        try all.appendSlice(gpa, id);
        try all.append(gpa, '\n');
    }
    var lines: usize = 0;
    for (all.items) |c| {
        if (c == '\n') lines += 1;
    }
    var skip = if (lines > recent_limit) lines - recent_limit else 0;
    var start: usize = 0;
    while (skip > 0) : (skip -= 1) {
        start = std.mem.indexOfScalarPos(u8, all.items, start, '\n').? + 1;
    }
    const p = try path(gpa, data, &.{"recent.txt"});
    defer gpa.free(p);
    // On a fresh install nothing has created the data directory yet.
    try Dir.cwd().createDirPath(io, data);
    try writeAll(io, p, all.items[start..]);
}

// ------------------------------------------------------------- quote command

fn quoteCommand(init: std.process.Init, args: []const [:0]const u8, data: []const u8, out: *Io.Writer) !void {
    const gpa = init.gpa;
    const io = init.io;

    var selected: [sources.len]bool = @splat(false);
    var all = false;
    var topic: ?usize = null;
    var color: ?bool = null;
    var language: Language = .english;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a: []const u8 = args[i];
        if (eql(a, "-t") or eql(a, "--topic")) {
            i += 1;
            if (i >= args.len) fail(out, "{s} needs a topic; see `dkscripture topics`\n", .{a});
            topic = db.topicIndex(args[i]) orelse fail(out, "unknown topic '{s}'; see `dkscripture topics`\n", .{args[i]});
        } else if (eql(a, "--no-color")) {
            color = false;
        } else if (eql(a, "--color")) {
            color = true;
        } else if (eql(a, "--latin")) {
            language = .latin;
        } else if (eql(a, "all")) {
            all = true;
        } else if (sourceIndex(a)) |s| {
            selected[s] = true;
        } else {
            fail(out, "unknown argument '{s}'\n\n{s}", .{ a, usage });
        }
    }

    var database = loadDb(gpa, io, data, language) catch return firstRunHint(out);
    defer database.deinit(gpa);
    const entries = database.entries;

    var has: [sources.len]bool = @splat(false);
    for (entries) |e| has[e.source] = true;

    const recent = try loadRecent(gpa, io, data);
    defer gpa.free(recent);

    // Which sources to show.
    var sel: [sources.len]usize = undefined;
    var n_sel: usize = 0;
    var any_named = false;
    for (selected) |b| any_named = any_named or b;
    if (all or any_named) {
        for (0..sources.len) |s| {
            if ((all or selected[s]) and has[s]) {
                sel[n_sel] = s;
                n_sel += 1;
            }
        }
    } else {
        if (entries.len == 0) return firstRunHint(out);
        sel[0] = pickSource(io, entries, recent, topic) orelse
            return out.writeAll("\n  (no quotes on that topic)\n");
        n_sel = 1;
    }
    // Sources that were asked for but have no quotes yet.
    var missing: [sources.len]bool = @splat(false);
    for (&missing, selected, has) |*m, named, present| m.* = (all or named) and !present;
    if (n_sel == 0) {
        if (!all and !any_named) return firstRunHint(out);
        try missingNotes(out, missing, language);
        try out.flush();
        std.process.exit(1);
    }

    // With several sources and no topic given, find a topic they all have.
    if (topic == null and n_sel > 1) {
        var use_recent = true;
        while (true) {
            var shared: u64 = ~@as(u64, 0);
            for (sel[0..n_sel]) |s| {
                var m: u64 = 0;
                for (entries) |e| {
                    if (e.source == s and (!use_recent or !isRecent(recent, e.id))) m |= e.tmask;
                }
                shared &= m;
            }
            if (shared != 0) {
                var pick = randomBelow(io, @popCount(shared));
                while (pick > 0) : (pick -= 1) shared &= shared - 1;
                topic = @ctz(shared);
                break;
            }
            if (!use_recent) break;
            use_recent = false;
        }
    }

    const use_color = color orelse (!hasEnv(init, "NO_COLOR") and (Io.File.stdout().isTty(io) catch false));

    var shown: [sources.len][]const u8 = undefined;
    var n_shown: usize = 0;
    var header_done = false;
    for (sel[0..n_sel]) |s| {
        const e = pickEntry(io, entries, recent, s, topic, true) orelse
            pickEntry(io, entries, recent, s, topic, false) orelse {
            try out.print("\n  (no {s} quotes on that topic)\n", .{sources[s].name});
            continue;
        };
        if (!header_done) {
            header_done = true;
            try out.writeAll("\n");
            if (topic) |t| {
                if (use_color) try out.writeAll(bold);
                try out.print("  \u{271D} {s}", .{db.topics[t].title});
                if (use_color) try out.writeAll(reset);
                try out.writeAll("\n\n");
            }
        }
        try showEntry(out, e, use_color);
        shown[n_shown] = e.id;
        n_shown += 1;
    }
    try missingNotes(out, missing, language);
    if (n_shown > 0) saveRecent(gpa, io, data, recent, shown[0..n_shown]) catch {};
}

/// Say how to get each source that is missing. The Catechism of the Catholic
/// Church is not built in, so `fetch` is how to get it.
fn missingNotes(out: *Io.Writer, missing: [sources.len]bool, language: Language) !void {
    for (sources, missing) |s, is_missing| {
        if (!is_missing) continue;
        // Never substitute English without saying so.
        if (language == .latin) {
            try out.print("  {s} is not available in Latin yet.\n", .{s.name});
            continue;
        }
        const command = if (s.kind == .custom) "build" else "fetch";
        try out.print("  No {s} quotes yet. To get them, run: dkscripture {s}\n", .{ s.name, command });
    }
}

fn hasEnv(init: std.process.Init, key: []const u8) bool {
    return init.environ_map.get(key) != null;
}

/// A random source for a single quote, by weight (Scripture counts double, so
/// it isn't drowned out). Only sources with a quote on `topic` take part, and
/// those with one not shown recently come first. Null if no source has any.
fn pickSource(io: Io, entries: []const Entry, recent: []const u8, topic: ?usize) ?usize {
    for ([_]bool{ true, false }) |avoid_recent| {
        var weights: [sources.len]usize = @splat(0);
        var total: usize = 0;
        for (&weights, sources, 0..) |*weight, source, s| {
            if (pickEntry(io, entries, recent, s, topic, avoid_recent) == null) continue;
            weight.* = source.weight;
            total += source.weight;
        }
        if (total == 0) continue;
        var roll = randomBelow(io, total);
        for (weights, 0..) |weight, s| {
            if (roll < weight) return s;
            roll -= weight;
        }
    }
    return null;
}

/// Random entry of source `s` (optionally on `topic`, optionally not recent).
fn pickEntry(io: Io, entries: []const Entry, recent: []const u8, s: usize, topic: ?usize, avoid_recent: bool) ?*const Entry {
    const bit: u64 = if (topic) |t| @as(u64, 1) << @intCast(t) else 0;
    var count: usize = 0;
    for (entries) |*e| {
        if (eligible(e, recent, s, bit, avoid_recent)) count += 1;
    }
    if (count == 0) return null;
    var want = randomBelow(io, count);
    for (entries) |*e| {
        if (!eligible(e, recent, s, bit, avoid_recent)) continue;
        if (want == 0) return e;
        want -= 1;
    }
    return null;
}

fn eligible(e: *const Entry, recent: []const u8, s: usize, bit: u64, avoid_recent: bool) bool {
    if (e.source != s) return false;
    if (bit != 0 and e.tmask & bit == 0) return false;
    if (avoid_recent and isRecent(recent, e.id)) return false;
    return true;
}

fn showEntry(out: *Io.Writer, e: *const Entry, color: bool) !void {
    try wrap(out, e.text, 72, "  ", color);
    if (color) try out.writeAll(dim);
    try out.print("      \u{2014} {s}", .{e.ref});
    if (color) try out.writeAll(reset);
    try out.writeAll("\n\n");
}

/// Word-wrap `text`. Bytes christ_on/christ_off switch red on and off
/// (or are dropped when colour is disabled).
fn wrap(out: *Io.Writer, text: []const u8, width: usize, indent: []const u8, color: bool) !void {
    var col: usize = 0;
    var in_red = false;
    try out.writeAll(indent);
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |w| {
        var visible: usize = 0;
        for (w) |c| {
            if (c == db.christ_on or c == db.christ_off) continue;
            if (c & 0xC0 != 0x80) visible += 1; // count UTF-8 code points
        }
        if (col > 0 and col + 1 + visible > width) {
            if (in_red and color) try out.writeAll(reset);
            try out.writeAll("\n");
            try out.writeAll(indent);
            if (in_red and color) try out.writeAll(red);
            col = 0;
        }
        if (col > 0) {
            try out.writeAll(" ");
            col += 1;
        }
        for (w) |c| {
            if (c == db.christ_on) {
                in_red = true;
                if (color) try out.writeAll(red);
            } else if (c == db.christ_off) {
                in_red = false;
                if (color) try out.writeAll(reset);
            } else try out.writeAll(&.{c});
        }
        col += visible;
    }
    if (in_red and color) try out.writeAll(reset);
    try out.writeAll("\n");
}

fn listTopics(gpa: Allocator, io: Io, data: []const u8, out: *Io.Writer) !void {
    var database = loadDb(gpa, io, data, .english) catch return firstRunHint(out);
    defer database.deinit(gpa);
    try out.print("{s:<14} {s:<32}", .{ "topic", "title" });
    for (sources) |s| try out.print(" {s:>6}", .{s.id});
    try out.writeAll("\n");
    for (db.topics, 0..) |t, ti| {
        try out.print("{s:<14} {s:<32}", .{ t.slug, t.title });
        const bit = @as(u64, 1) << @intCast(ti);
        for (0..sources.len) |si| {
            var n: usize = 0;
            for (database.entries) |e| {
                if (e.source == si and e.tmask & bit != 0) n += 1;
            }
            try out.print(" {d:>6}", .{n});
        }
        try out.writeAll("\n");
    }
    var has: [sources.len]bool = @splat(false);
    for (database.entries) |e| has[e.source] = true;
    var missing: [sources.len]bool = undefined;
    for (&missing, has) |*m, present| m.* = !present;
    try missingNotes(out, missing, .english);
}

// -------------------------------------------------------------------- fetch

fn runCurl(gpa: Allocator, io: Io, argv: []const []const u8) !void {
    const res = std.process.run(gpa, io, .{ .argv = argv }) catch |e| {
        std.debug.print("could not run curl ({s}); is it installed?\n", .{@errorName(e)});
        return e;
    };
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    switch (res.term) {
        .exited => |code| if (code == 0) return,
        else => {},
    }
    std.debug.print("download failed: {s}\n", .{res.stderr});
    return error.DownloadFailed;
}

/// How latin.zig runs curl; tests substitute their own.
const CurlRunner = struct {
    gpa: Allocator,
    io: Io,

    pub fn run(r: CurlRunner, argv: []const []const u8) !void {
        try runCurl(r.gpa, r.io, argv);
    }

    pub fn note(_: CurlRunner, message: []const u8) void {
        std.debug.print("{s}", .{message});
    }
};

// Checks that each download is the whole of the expected file.

fn isDouayRheims(body: []const u8) bool {
    return body.len >= 5_000_000 and
        std.mem.indexOf(u8, body, "*** END OF THE PROJECT GUTENBERG EBOOK") != null and
        parse.bookCount(body) == required.bible_books;
}

fn isTrent(body: []const u8) bool {
    return body.len >= 1_300_000 and !downloader.startsLikeMarkup(body) and
        std.mem.indexOf(u8, body, "CATECHISM") != null;
}

/// The real table of contents links 374 pages.
const min_ccc_pages = 370;

fn isCccIndex(body: []const u8) bool {
    if (!downloader.isWholeHtml(body)) return false;
    // Page names are short and distinct, so counting needs little memory.
    var buf: [64 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const names = parse.cccPageNames(fba.allocator(), body) catch return false;
    return names.len >= min_ccc_pages;
}

fn isCccPage(body: []const u8) bool {
    return downloader.isWholeHtml(body) and std.mem.indexOf(u8, body, "__P") != null;
}

fn fetch(gpa: Allocator, io: Io, data: []const u8, force: bool, runner: anytype) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const raw = try path(arena, data, &.{"raw"});
    const ccc_dir = try path(arena, raw, &.{"ccc"});
    try Dir.cwd().createDirPath(io, ccc_dir);

    runner.note("Douay-Rheims Bible (Project Gutenberg)...\n");
    _ = try downloader.download(gpa, io, raw, &.{
        .{ .url = dr_url, .mirror = dr_mirror, .name = "douay-rheims.txt", .check = isDouayRheims },
    }, force, runner);

    runner.note("Catechism of the Council of Trent (archive.org)...\n");
    _ = try downloader.download(gpa, io, raw, &.{
        .{ .url = trent_url, .name = "trent-mchugh-callan.txt", .check = isTrent },
    }, force, runner);

    // CCC: table of contents first, then every page in a single curl run
    // (one connection, polite to the Vatican server).
    runner.note(
        \\Catechism of the Catholic Church (vatican.va).
        \\  Copyright Libreria Editrice Vaticana. This download is for your own
        \\  machine; do not redistribute it without permission.
        \\
    );
    _ = try downloader.download(gpa, io, ccc_dir, &.{
        .{ .url = ccc_base ++ "_INDEX.HTM", .name = "_INDEX.HTM", .check = isCccIndex },
    }, force, runner);

    const index = try readAll(arena, io, try path(arena, ccc_dir, &.{"_INDEX.HTM"}));
    const names = try parse.cccPageNames(arena, index);
    const pages = try arena.alloc(downloader.Item, names.len);
    for (names, pages) |name, *page| {
        page.* = .{ .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ ccc_base, name }), .name = name, .check = isCccPage };
    }
    _ = try downloader.download(gpa, io, ccc_dir, pages, force, runner);
}

// -------------------------------------------------------------------- build

fn buildCommand(gpa: Allocator, io: Io, data: []const u8, out: *Io.Writer) !void {
    build(gpa, io, data, out, required) catch |e| switch (e) {
        error.IncompleteBuild => {
            try out.writeAll(
                \\The database was not changed. For a damaged or missing download, run
                \\`dkscripture fetch`; add -f to download everything again.
                \\
            );
            try out.flush();
            std.process.exit(1);
        },
        else => return e,
    };
    if (fileExists(gpa, io, data, "raw/latin/vulgate.zip")) try buildLatin(gpa, io, data, out);
}

fn fileExists(gpa: Allocator, io: Io, data: []const u8, name: []const u8) bool {
    const p = path(gpa, data, &.{name}) catch return false;
    defer gpa.free(p);
    Dir.cwd().access(io, p, .{}) catch return false;
    return true;
}

/// Make the Latin Bible database to match the English one in use.
fn buildLatin(gpa: Allocator, io: Io, data: []const u8, out: *Io.Writer) !void {
    var english = try loadDb(gpa, io, data, .english);
    defer english.deinit(gpa);
    try Dir.cwd().createDirPath(io, data);
    vulgate.build(gpa, io, data, english.body, out, .{}) catch |e| switch (e) {
        error.IncompleteBuild => {
            try out.writeAll("The Latin database was not changed.\n");
            try out.flush();
            std.process.exit(1);
        },
        else => return e,
    };
}

/// Extract candidate quotes from every source, tag them by topic and write
/// the combined database to `quotes.tsv`. If any built-in source is missing or
/// yields less than `need`, nothing is written.
fn build(gpa: Allocator, io: Io, data: []const u8, out: *Io.Writer, need: Requirements) !void {
    const dr_raw = try path(gpa, data, &.{ "raw", "douay-rheims.txt" });
    defer gpa.free(dr_raw);
    const dr_text = readAll(gpa, io, dr_raw) catch {
        try out.writeAll("Sources not downloaded yet. Run `dkscripture fetch` first.\n");
        return error.IncompleteBuild;
    };
    defer gpa.free(dr_text);
    // First the books, because that gives the clearest message.
    const books = parse.bookCount(dr_text);
    if (books < need.bible_books) {
        try out.print("dr: found {d} of {d} books.\n", .{ books, need.bible_books });
        return error.IncompleteBuild;
    }
    if (need.whole_files and !isDouayRheims(dr_text)) {
        try out.writeAll("dr: the Bible file is incomplete or is not the Bible.\n");
        return error.IncompleteBuild;
    }

    var cl = try db.Classifier.init(gpa);
    defer cl.deinit();
    var all: std.ArrayList(u8) = .empty;
    defer all.deinit(gpa);
    try all.appendSlice(gpa, db.header ++ "\n");

    for (sources, need.quotes) |s, min_kept| {
        const candidates: []u8 = switch (s.kind) {
            .dr => try parse.douayRheims(gpa, dr_text),
            .trent => blk: {
                const p = try path(gpa, data, &.{ "raw", "trent-mchugh-callan.txt" });
                defer gpa.free(p);
                const text = readAll(gpa, io, p) catch {
                    try out.print("{s}: raw text missing.\n", .{s.id});
                    return error.IncompleteBuild;
                };
                defer gpa.free(text);
                if (need.whole_files and !isTrent(text)) {
                    try out.print("{s}: the text file is incomplete or is not the catechism.\n", .{s.id});
                    return error.IncompleteBuild;
                }
                break :blk try parse.trent(gpa, text, dr_text);
            },
            .ccc => blk: {
                const idx = try path(gpa, data, &.{ "raw", "ccc", "_INDEX.HTM" });
                defer gpa.free(idx);
                const index = readAll(gpa, io, idx) catch {
                    try out.print("{s}: raw pages missing.\n", .{s.id});
                    return error.IncompleteBuild;
                };
                defer gpa.free(index);
                const names = try parse.cccPageNames(gpa, index);
                defer gpa.free(names);
                var q: parse.Quotes = .empty;
                errdefer q.deinit(gpa);
                var ccc: parse.Ccc = .{};
                defer ccc.deinit(gpa);
                for (names) |name| {
                    const pp = try path(gpa, data, &.{ "raw", "ccc", name });
                    defer gpa.free(pp);
                    const html = readAll(gpa, io, pp) catch {
                        try out.print("{s}: page {s} is missing.\n", .{ s.id, name });
                        return error.IncompleteBuild;
                    };
                    defer gpa.free(html);
                    if (!isCccPage(html)) {
                        try out.print("{s}: page {s} is damaged.\n", .{ s.id, name });
                        return error.IncompleteBuild;
                    }
                    try ccc.page(gpa, html, &q);
                }
                if (ccc.found < need.ccc_paragraphs) {
                    try out.print("{s}: found {d} paragraphs, expected at least {d}.\n", .{ s.id, ccc.found, need.ccc_paragraphs });
                    return error.IncompleteBuild;
                }
                try out.print("{s}: {d} numbered paragraphs found\n", .{ s.id, ccc.found });
                break :blk try q.toOwnedSlice(gpa);
            },
            .custom => blk: {
                const file = try std.fmt.allocPrint(gpa, "{s}.tsv", .{s.id});
                defer gpa.free(file);
                const p = try path(gpa, data, &.{file});
                defer gpa.free(p);
                const text = readAll(gpa, io, p) catch {
                    try out.print("{s}: {s} is missing.\n", .{ s.id, file });
                    return error.IncompleteBuild;
                };
                defer gpa.free(text);
                var line: usize = 0;
                break :blk parse.customQuotes(gpa, text, &line) catch |e| switch (e) {
                    error.BadLine => {
                        try out.print("{s}: line {d} of {s} is not `reference<TAB>text`.\n", .{ s.id, line, file });
                        return error.IncompleteBuild;
                    },
                    else => return e,
                };
            },
        };
        defer gpa.free(candidates);

        var total: usize = 0;
        for (candidates) |c| {
            if (c == '\n') total += 1;
        }
        const kept = try db.addCandidates(gpa, &cl, &all, s.id, candidates);
        try out.print("{s}: {d} passages, {d} kept with topics\n", .{ s.id, total, kept });
        if (kept < min_kept) {
            try out.print("{s}: expected at least {d} quotes.\n", .{ s.id, min_kept });
            return error.IncompleteBuild;
        }
    }

    const p = try path(gpa, data, &.{"quotes.tsv"});
    defer gpa.free(p);
    // Write beside the old file, then rename, so an interrupted write cannot
    // leave a partial database.
    const part = try path(gpa, data, &.{"quotes.tsv.part"});
    defer gpa.free(part);
    errdefer Dir.cwd().deleteFile(io, part) catch {};
    try writeAll(io, part, all.items);
    try Dir.rename(Dir.cwd(), part, Dir.cwd(), p, io);
    try out.print("Wrote {s}\n", .{p});
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

/// `s` repeated `n` times (`.text`), for test fixtures.
fn Repeated(comptime s: []const u8, comptime n: usize) type {
    return struct {
        const text = blk: {
            var out: [s.len * n]u8 = undefined;
            @setEvalBranchQuota(100_000);
            for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
            const final = out;
            break :blk &final;
        };
    };
}

fn tmpData(tmp: *const testing.TmpDir, buf: []u8) ![]u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
}

fn testEntry(id: []const u8, source: usize, tmask: u64) Entry {
    return .{ .id = id, .source = source, .tmask = tmask, .topics = "", .ref = "ref", .text = "text" };
}

fn expectWrap(text: []const u8, width: usize, color: bool, want: []const u8) !void {
    var buf: [512]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try wrap(&w, text, width, "  ", color);
    try testing.expectEqualStrings(want, w.buffered());
}

test "wrap breaks at the width" {
    try expectWrap("aaa bbb ccc ddd", 7, false, "  aaa bbb\n  ccc ddd\n");
}

test "wrap counts characters, not bytes" {
    try expectWrap("\u{e6}\u{e6}\u{e6} \u{e6}\u{e6}\u{e6}", 7, false, "  \u{e6}\u{e6}\u{e6} \u{e6}\u{e6}\u{e6}\n");
}

test "wrap turns red off at line ends and back on" {
    const text = "aa \x01bb cc\x02 dd";
    try expectWrap(text, 5, true, "  aa " ++ red ++ "bb" ++ reset ++ "\n  " ++ red ++ "cc" ++ reset ++ " dd\n");
    try expectWrap(text, 5, false, "  aa bb\n  cc dd\n");
}

test "showEntry prints the text and reference" {
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    const e = testEntry("1", 0, 0);
    try showEntry(&w, &e, false);
    try testing.expectEqualStrings("  text\n      \u{2014} ref\n\n", w.buffered());
}

test "isRecent matches whole ids only" {
    try testing.expect(isRecent("abc\ndef\n", "def"));
    try testing.expect(!isRecent("abc\ndef\n", "ab"));
}

test "history is appended to and limited" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);

    try saveRecent(testing.allocator, testing.io, data, "a\n", &.{ "b", "c" });
    const first = try loadRecent(testing.allocator, testing.io, data);
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("a\nb\nc\n", first);

    try saveRecent(testing.allocator, testing.io, data, "old\n" ++ Repeated("x\n", recent_limit - 1).text, &.{"new"});
    const second = try loadRecent(testing.allocator, testing.io, data);
    defer testing.allocator.free(second);
    try testing.expectEqualStrings(Repeated("x\n", recent_limit - 1).text ++ "new\n", second);
}

test "pickEntry respects source, topic and history" {
    const entries = [_]Entry{
        testEntry("a", 0, 1), testEntry("b", 0, 2), testEntry("c", 1, 1), testEntry("d", 0, 1),
    };
    for (0..20) |_| {
        try testing.expectEqualStrings("d", pickEntry(testing.io, &entries, "a\n", 0, 0, true).?.id);
    }
    try testing.expectEqualStrings("c", pickEntry(testing.io, &entries, "", 1, null, true).?.id);
    try testing.expectEqual(null, pickEntry(testing.io, &entries, "c\n", 1, null, true));
    try testing.expectEqualStrings("c", pickEntry(testing.io, &entries, "c\n", 1, null, false).?.id);
    try testing.expectEqual(null, pickEntry(testing.io, &entries, "", 1, 1, false));
}

/// How often each source is chosen in many tries.
fn tallySources(entries: []const Entry, recent: []const u8, topic: ?usize) [sources.len]usize {
    var count: [sources.len]usize = @splat(0);
    for (0..400) |_| {
        if (pickSource(testing.io, entries, recent, topic)) |s| count[s] += 1;
    }
    return count;
}

test "a random quote only picks sources that have the topic" {
    // Topic 0 is in sources 0 and 1; topic 1 only in source 0.
    const entries = [_]Entry{ testEntry("a", 0, 1), testEntry("b", 1, 1), testEntry("c", 0, 2), testEntry("d", 2, 4) };
    const only_first = tallySources(&entries, "", 1);
    try testing.expectEqual(@as(usize, 400), only_first[0]);

    const both = tallySources(&entries, "", 0);
    try testing.expectEqual(@as(usize, 400), both[0] + both[1]);
    try testing.expect(both[0] > 0 and both[1] > 0);
}

test "a random quote keeps Scripture's double weight" {
    const entries = [_]Entry{ testEntry("a", 0, 1), testEntry("b", 1, 1), testEntry("c", 2, 1) };
    const count = tallySources(&entries, "", null);
    // Expected 200, 100 and 100. The bounds are over five deviations wide.
    try testing.expect(count[0] > 145 and count[0] < 255);
    try testing.expect(count[1] > 50 and count[1] < 150);
    try testing.expect(count[2] > 50 and count[2] < 150);
}

test "a random quote prefers a source with something not seen recently" {
    const entries = [_]Entry{ testEntry("a", 0, 1), testEntry("b", 1, 1) };
    try testing.expectEqual(@as(usize, 400), tallySources(&entries, "a\n", 0)[1]);
    // Everything seen: repeat rather than show nothing.
    const again = tallySources(&entries, "a\nb\n", 0);
    try testing.expectEqual(@as(usize, 400), again[0] + again[1]);
}

test "no source has the topic" {
    const entries = [_]Entry{testEntry("a", 0, 1)};
    try testing.expectEqual(null, pickSource(testing.io, &entries, "", 1));
}

test "a user database replaces the built-in one" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);

    var builtin_db = try loadDb(testing.allocator, testing.io, data, .english);
    defer builtin_db.deinit(testing.allocator);
    try testing.expect(builtin_db.entries.len > 1000);

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "quotes.tsv", .data = db.header ++ "\nid1\tccc\tmercy,nonsense\tMine\tMy text\nid2\tunknown\tmercy\tr\tt\n" });
    var user_db = try loadDb(testing.allocator, testing.io, data, .english);
    defer user_db.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), user_db.entries.len);
    try testing.expectEqualStrings("Mine", user_db.entries[0].ref);
    try testing.expectEqualStrings("My text", user_db.entries[0].text);
    try testing.expectEqual(@as(u64, 1) << @intCast(db.topicIndex("mercy").?), user_db.entries[0].tmask);
}

test "an outdated or empty user database is not used" {
    // The warning is expected; keep the test output quiet.
    const level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = level;

    for ([_][]const u8{
        "",
        "id1\tccc\tmercy\tOld\tOld text\n",
        "# dkscripture database, version 2\nid1\tccc\tmercy\tOld\tOld text\n",
    }) |old| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var buf: [128]u8 = undefined;
        const data = try tmpData(&tmp, &buf);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "quotes.tsv", .data = old });
        var database = try loadDb(testing.allocator, testing.io, data, .english);
        defer database.deinit(testing.allocator);
        try testing.expect(database.entries.len > 1000);
        // The file itself is left alone.
        const kept = try tmp.dir.readFileAlloc(testing.io, "quotes.tsv", testing.allocator, .limited(1024));
        defer testing.allocator.free(kept);
        try testing.expectEqualStrings(old, kept);
    }
}

/// The red spans of one built-in verse, joined with "|".
fn redWords(ref: []const u8, out: []u8) ![]const u8 {
    var database = try loadDb(testing.allocator, testing.io, "/dev/null/none", .english);
    defer database.deinit(testing.allocator);
    var w = Io.Writer.fixed(out);
    for (database.entries) |e| {
        if (!std.mem.startsWith(u8, e.ref, ref) or !std.mem.startsWith(u8, e.ref[ref.len..], " (")) continue;
        var rest = e.text;
        while (std.mem.indexOfScalar(u8, rest, db.christ_on)) |a| {
            const b = std.mem.indexOfScalarPos(u8, rest, a, db.christ_off).?;
            if (w.buffered().len > 0) try w.writeAll("|");
            try w.writeAll(rest[a + 1 .. b]);
            rest = rest[b + 1 ..];
        }
        return w.buffered();
    }
    return error.VerseNotFound;
}

test "built-in red letters: other speakers and narration are not red" {
    var buf: [1024]u8 = undefined;
    for ([_][]const u8{
        "Matthew 26:63", "Mark 1:8",  "Mark 5:23",  "Mark 14:31", "Mark 15:37", "Luke 3:7",
        "Luke 18:38",    "John 1:23", "John 19:35", "John 20:18", "John 11:13",
    }) |ref| try testing.expectEqualStrings("", try redWords(ref, &buf));
    for ([_][2][]const u8{
        .{ "Matthew 8:13", "Go, and as thou hast believed, so be it done to thee." },
        .{ "Luke 23:46", "Father, into thy hands I commend my spirit." },
        .{ "John 20:16", "Mary." },
        .{ "John 19:30", "It is consummated." },
        .{ "John 21:17", "Simon, son of John, lovest thou me?|Feed my sheep." },
    }) |c| try testing.expectEqualStrings(c[1], try redWords(c[0], &buf));
}

test "built-in red letters match the reviewed table exactly" {
    var database = try loadDb(testing.allocator, testing.io, "/dev/null/none", .english);
    defer database.deinit(testing.allocator);
    var in_database: usize = 0;
    for (database.entries) |e| in_database += std.mem.count(u8, e.text, &.{db.christ_on});
    var listed: usize = 0;
    var lines = std.mem.splitScalar(u8, @embedFile("words_of_christ.tsv"), '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        listed += 1;
        var buf: [1024]u8 = undefined;
        const tab = std.mem.indexOfScalar(u8, line, '\t').?;
        const red_words = try redWords(line[0..tab], &buf);
        try testing.expect(std.mem.indexOf(u8, red_words, line[tab + 1 ..]) != null);
    }
    try testing.expectEqual(listed, in_database);
}

test "the built-in database is well formed" {
    const gpa = testing.allocator;
    var ids = std.StringHashMap(void).init(gpa);
    defer ids.deinit();
    var counts: [sources.len]usize = @splat(0);
    var lines = std.mem.splitScalar(u8, embedded_quotes, '\n');
    try testing.expectEqualStrings(db.header, lines.next().?);
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        try testing.expectEqual(@as(usize, 4), std.mem.count(u8, line, "\t"));
        var f = std.mem.splitScalar(u8, line, '\t');
        try testing.expect(!(try ids.getOrPut(f.next().?)).found_existing);
        counts[sourceIndex(f.next().?) orelse return error.UnknownSource] += 1;
        var tags = std.mem.splitScalar(u8, f.next().?, ',');
        while (tags.next()) |t| try testing.expect(db.topicIndex(t) != null);
        try testing.expect(f.next().?.len > 0);
        // Red markers come in pairs, in order.
        var open = false;
        for (f.next().?) |c| {
            if (c != db.christ_on and c != db.christ_off) continue;
            try testing.expectEqual(c == db.christ_off, open);
            open = !open;
        }
        try testing.expect(!open);
    }
    for (sources, counts) |s, n| {
        if (s.kind != .ccc) try testing.expect(n > 100);
    }
}

// The CCC is under copyright, so none of it may be in the repository. If this
// fails, data/quotes.tsv was probably copied from a full build; see README.md.
test "the built-in database holds nothing from the Catechism of the Catholic Church" {
    try testing.expect(std.mem.indexOf(u8, embedded_quotes, "\tccc\t") == null);
    try testing.expect(std.mem.indexOf(u8, embedded_quotes, "CCC \u{a7}") == null);
}

test "missing sources say how to get them" {
    var buf: [512]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    var missing: [sources.len]bool = @splat(false);
    try missingNotes(&w, missing, .english);
    try testing.expectEqualStrings("", w.buffered());
    missing[sourceIndex("ccc").?] = true;
    try missingNotes(&w, missing, .english);
    try testing.expectEqualStrings("  No Catechism of the Catholic Church quotes yet. To get them, run: dkscripture fetch\n", w.buffered());
}

test "the built-in Bible quotes cite all 73 books, each verse once" {
    const gpa = testing.allocator;
    var books = std.StringHashMap(void).init(gpa);
    defer books.deinit();
    var refs = std.StringHashMap(void).init(gpa);
    defer refs.deinit();
    var charity_is_patient = false;
    var lines = std.mem.splitScalar(u8, embedded_quotes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        _ = f.next();
        if (!eql(f.next() orelse continue, "dr")) continue;
        _ = f.next();
        const ref = f.next().?;
        try testing.expect(!(try refs.getOrPut(ref)).found_existing);
        // "<book> <chapter>:<verse> (Douay-Rheims)"
        const colon = std.mem.indexOfScalar(u8, ref, ':').?;
        try books.put(ref[0..std.mem.lastIndexOfScalar(u8, ref[0..colon], ' ').?], {});
        if (std.mem.startsWith(u8, f.rest(), "Charity is patient")) {
            try testing.expectEqualStrings("1 Corinthians 13:4 (Douay-Rheims)", ref);
            charity_is_patient = true;
        }
    }
    try testing.expectEqual(@as(u32, 73), books.count());
    try testing.expect(charity_is_patient);
}

test "damaged English downloads are recognised" {
    const gpa = testing.allocator;
    var bible: std.ArrayList(u8) = .empty;
    defer bible.deinit(gpa);
    for (0..73) |i| {
        var line: [32]u8 = undefined;
        try bible.appendSlice(gpa, try std.fmt.bufPrint(&line, "Book{c}{c} Chapter 1\n", .{ 'a' + @as(u8, @intCast(i / 26)), 'a' + @as(u8, @intCast(i % 26)) }));
    }
    try bible.appendNTimes(gpa, ' ', 5_000_000);
    try testing.expect(!isDouayRheims(bible.items)); // no end marker: cut off
    try bible.appendSlice(gpa, "\n*** END OF THE PROJECT GUTENBERG EBOOK X ***\n");
    try testing.expect(isDouayRheims(bible.items));
    bible.items[0] = '1'; // a header is lost, so a book is missing
    try testing.expect(!isDouayRheims(bible.items));

    const trent = try gpa.alloc(u8, 1_300_000);
    defer gpa.free(trent);
    @memset(trent, ' ');
    @memcpy(trent[10..19], "CATECHISM");
    try testing.expect(isTrent(trent));
    try testing.expect(!isTrent(trent[0 .. trent.len - 1]));
    trent[0] = '<';
    try testing.expect(!isTrent(trent));

    var index: std.ArrayList(u8) = .empty;
    defer index.deinit(gpa);
    try index.appendSlice(gpa, "<html>");
    for (0..min_ccc_pages) |i| {
        var link: [32]u8 = undefined;
        try index.appendSlice(gpa, try std.fmt.bufPrint(&link, " __P{d}.HTM", .{i}));
    }
    try testing.expect(!isCccIndex(index.items)); // cut off
    try index.appendSlice(gpa, "</html>\r\n");
    try testing.expect(isCccIndex(index.items));
    try testing.expect(!isCccIndex("<html>__P1.HTM</html>"));
    try testing.expect(isCccPage("<html><a href=__P2.HTM></a></html>"));
    try testing.expect(!isCccPage("<html>Service unavailable</html>"));
    try testing.expect(!isCccPage("<html><a href=__P2.HTM></a>"));
}

test "the built-in Latin Bible matches the English one" {
    var english = try loadDb(testing.allocator, testing.io, "/dev/null/none", .english);
    defer english.deinit(testing.allocator);
    var latin_db = try loadDb(testing.allocator, testing.io, "/dev/null/none", .latin);
    defer latin_db.deinit(testing.allocator);
    try testing.expect(isCurrentDatabase(embedded_latin));

    var by_id = std.StringHashMap(Entry).init(testing.allocator);
    defer by_id.deinit();
    for (english.entries) |e| try by_id.put(e.id, e);
    var books = std.StringHashMap(void).init(testing.allocator);
    defer books.deinit();
    for (latin_db.entries) |e| {
        // Same id (so history is shared), source and topics; Latin text, no red.
        const twin = by_id.get(e.id) orelse return error.NoEnglishTwin;
        try testing.expectEqual(sourceIndex("dr").?, e.source);
        try testing.expectEqualStrings(twin.topics, e.topics);
        try testing.expect(std.mem.endsWith(u8, e.ref, " (Vulgata Clementina)"));
        try testing.expect(!std.mem.eql(u8, twin.text, e.text));
        try testing.expect(std.mem.indexOfAny(u8, e.text, "[]\x01\x02") == null);
        const colon = std.mem.indexOfScalar(u8, e.ref, ':').?;
        try books.put(e.ref[0..std.mem.lastIndexOfScalar(u8, e.ref[0..colon], ' ').?], {});
    }
    try testing.expectEqual(@as(u32, 73), books.count());
    var dr: usize = 0;
    for (english.entries) |e| {
        if (e.source == sourceIndex("dr").?) dr += 1;
    }
    try testing.expectEqual(dr - 25, latin_db.entries.len); // left out: see vulgate_map.tsv
}

test "built-in Latin: known verses" {
    var latin_db = try loadDb(testing.allocator, testing.io, "/dev/null/none", .latin);
    defer latin_db.deinit(testing.allocator);
    for ([_][2][]const u8{
        .{ "Ioannes 3:16", "Sic enim Deus dilexit mundum" },
        .{ "I ad Corinthios 13:4", "Caritas patiens est" },
        .{ "I Ioannis 4:16", "Deus caritas est" },
        .{ "Iudith 4:8", "Et clamavit omnis populus ad Dominum" },
        .{ "Psalmus 113:21", "Benedixit omnibus qui timent Dominum" },
        .{ "Tobias 7:5", "Cumque multa bona loqueretur de eo" },
    }) |want| {
        for (latin_db.entries) |e| {
            if (!std.mem.startsWith(u8, e.ref, want[0]) or !std.mem.startsWith(u8, e.ref[want[0].len..], " (")) continue;
            try testing.expect(std.mem.indexOf(u8, e.text, want[1]) != null);
            break;
        } else return error.VerseNotFound;
    }
}

test "fetch options" {
    var bad: []const u8 = "";
    try testing.expectEqual(FetchOptions{}, try parseFetchArgs(&.{}, &bad));
    try testing.expectEqual(FetchOptions{ .force = true }, try parseFetchArgs(&.{"--force"}, &bad));
    try testing.expectEqual(FetchOptions{ .force = true, .latin = true }, try parseFetchArgs(&.{ "--latin", "-f" }, &bad));
    try testing.expectError(error.UnknownOption, parseFetchArgs(&.{"--latn"}, &bad));
    try testing.expectEqualStrings("--latn", bad);
}

const test_verse = "Matthew Chapter 5\n\n5:7. Blessed are the merciful: for they shall obtain mercy from God.\n";
// Trent only keeps words found in the Bible text, so reuse the verse's words.
const test_trent_line = "Blessed are the merciful, for they shall obtain mercy from God, for they are the merciful, " ++
    "for they shall obtain mercy from God, for they are blessed from God.";
const test_ccc_page = "<html><p class=MsoNormal>5\nBlessed are the merciful: for they shall obtain mercy from God.</p>__P2</html>";

/// A complete, tiny set of English sources.
fn writeSources(dir: Dir) !void {
    try dir.createDirPath(testing.io, "raw/ccc");
    for ([_][2][]const u8{
        .{ "raw/douay-rheims.txt", test_verse },
        .{ "raw/trent-mchugh-callan.txt", test_trent_line },
        .{ "raw/ccc/_INDEX.HTM", "<a href=\"__P1.HTM\">one</a> <a href=\"__P2.HTM\">two</a>" },
        .{ "raw/ccc/__P1.HTM", test_ccc_page },
        // With two pages, losing one still leaves enough quotes, so only the
        // missing-page check can stop the build.
        .{ "raw/ccc/__P2.HTM", "<html><p class=MsoNormal>6\nBlessed are the merciful: for they shall obtain mercy from God.</p>__P1</html>" },
    }) |f| try dir.writeFile(testing.io, .{ .sub_path = f[0], .data = f[1] });
}

/// `build` must fail and leave the existing database alone.
fn expectDatabaseKept(tmp: *const testing.TmpDir, data: []const u8, need: Requirements) !void {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "quotes.tsv", .data = "good" });
    var log: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&log);
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, &w, need));
    const got = try tmp.dir.readFileAlloc(testing.io, "quotes.tsv", testing.allocator, .limited(1024));
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("good", got);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "quotes.tsv.part", .{}));
}

const one_each: Requirements = .{ .quotes = @splat(1), .bible_books = 1, .ccc_paragraphs = 1, .whole_files = false };

test "build writes a database from complete sources" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);
    try writeSources(tmp.dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "quotes.tsv", .data = "old" });

    var log: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&log);
    try build(testing.allocator, testing.io, data, &w, one_each);

    var database = try loadDb(testing.allocator, testing.io, data, .english);
    defer database.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 4), database.entries.len);
    try testing.expectEqualStrings("Matthew 5:7 (Douay-Rheims)", database.entries[0].ref);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "quotes.tsv.part", .{}));
}

test "build keeps the database when a source is missing" {
    for ([_][]const u8{
        "raw/douay-rheims.txt", "raw/trent-mchugh-callan.txt", "raw/ccc/_INDEX.HTM", "raw/ccc/__P2.HTM",
    }) |missing| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var buf: [128]u8 = undefined;
        const data = try tmpData(&tmp, &buf);
        try writeSources(tmp.dir);
        // The full set builds, so the failure below is due to the missing file.
        var log: [2048]u8 = undefined;
        var w = Io.Writer.fixed(&log);
        try build(testing.allocator, testing.io, data, &w, one_each);
        try tmp.dir.deleteFile(testing.io, missing);
        try expectDatabaseKept(&tmp, data, one_each);
    }
}

test "build keeps the database when a source is wrong or too small" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);
    try writeSources(tmp.dir);
    // Fine for the tiny fixtures, but far below what real sources give.
    try expectDatabaseKept(&tmp, data, required);
    var whole = one_each;
    whole.whole_files = true; // the tiny fixtures are not whole downloads
    try expectDatabaseKept(&tmp, data, whole);
    // Each requirement is enough on its own to stop the build.
    var books = one_each;
    books.bible_books = 2;
    try expectDatabaseKept(&tmp, data, books);
    var paragraphs = one_each;
    paragraphs.ccc_paragraphs = 3;
    try expectDatabaseKept(&tmp, data, paragraphs);
    for (0..sources.len) |s| {
        var quotes = one_each;
        quotes.quotes[s] = 100;
        try expectDatabaseKept(&tmp, data, quotes);
    }
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/douay-rheims.txt", .data = "<html>error</html>" });
    try expectDatabaseKept(&tmp, data, one_each);
}

/// A Bible file that passes the whole-file check: 73 books and the end marker.
fn appendWholeBible(gpa: Allocator, bible: *std.ArrayList(u8)) !void {
    try bible.appendSlice(gpa, test_verse ++ "\n");
    for (1..73) |i| {
        var line: [32]u8 = undefined;
        try bible.appendSlice(gpa, try std.fmt.bufPrint(&line, "Book{c}{c} Chapter 1\n", .{ 'a' + @as(u8, @intCast(i / 26)), 'a' + @as(u8, @intCast(i % 26)) }));
    }
    try bible.appendNTimes(gpa, ' ', 5_000_000);
    try bible.appendSlice(gpa, "\n*** END OF THE PROJECT GUTENBERG EBOOK X ***\n");
}

fn expectBuildMessage(data: []const u8, need: Requirements, message: []const u8) !void {
    var log: [2048]u8 = undefined;
    var w = Io.Writer.fixed(&log);
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, &w, need));
    try testing.expect(std.mem.indexOf(u8, w.buffered(), message) != null);
}

test "build checks that the Bible and Trent files are whole" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);
    try writeSources(tmp.dir);
    var need = one_each;
    need.whole_files = true;
    try expectBuildMessage(data, need, "dr: the Bible file is incomplete");

    // With a whole Bible, the tiny Trent file is what gets rejected.
    var bible: std.ArrayList(u8) = .empty;
    defer bible.deinit(testing.allocator);
    try appendWholeBible(testing.allocator, &bible);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/douay-rheims.txt", .data = bible.items });
    try expectBuildMessage(data, need, "trent: the text file is incomplete");
}

test "build keeps the database when a CCC page is damaged" {
    // An error page, and a page cut off after a complete paragraph. The other
    // page still satisfies the counts, so only the page check can stop these.
    for ([_][]const u8{
        "<html>Service unavailable</html>",
        test_ccc_page[0 .. test_ccc_page.len - "__P2</html>".len],
    }) |damaged| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        var buf: [128]u8 = undefined;
        const data = try tmpData(&tmp, &buf);
        try writeSources(tmp.dir);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/ccc/__P2.HTM", .data = damaged });
        try expectDatabaseKept(&tmp, data, one_each);
    }
}

test "the required quote counts are met by the built-in database" {
    var counts: [sources.len]usize = @splat(0);
    var lines = std.mem.splitScalar(u8, embedded_quotes, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        _ = f.next();
        counts[sourceIndex(f.next() orelse continue) orelse continue] += 1;
    }
    // Met by the real sources, and close enough to them to notice a loss. The
    // CCC is not built in; a full build of the real sources keeps 1844.
    for (sources, counts, required.quotes) |s, built_in, need| {
        const have = if (s.kind == .ccc) 1844 else built_in;
        try testing.expect(have >= need and need * 10 >= have * 9);
    }
    try testing.expectEqual(@as(usize, 73), required.bible_books);
    try testing.expectEqual(@as(usize, 2865), required.ccc_paragraphs);
    try testing.expect(required.whole_files);
}

test "history is saved on a fresh install" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    var sub: [160]u8 = undefined;
    const data = try std.fmt.bufPrint(&sub, "{s}/not/created/yet", .{try tmpData(&tmp, &buf)});
    try saveRecent(testing.allocator, testing.io, data, "", &.{"a"});
    const got = try loadRecent(testing.allocator, testing.io, data);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("a\n", got);
}

test "known bug CLI-13: a missing final newline does not join two ids" {
    if (!@import("test_options").known_bugs) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try tmpData(&tmp, &buf);
    try saveRecent(testing.allocator, testing.io, data, "a", &.{"b"});
    const got = try loadRecent(testing.allocator, testing.io, data);
    defer testing.allocator.free(got);
    try testing.expect(isRecent(got, "a"));
}

test {
    _ = parse;
    _ = db;
    _ = latin;
    _ = downloader;
    _ = vulgate;
}
