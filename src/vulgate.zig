//! The Latin database, `quotes-la.tsv`: the Bible, made here, and the Catechism
//! of the Catholic Church if its Latin pages were downloaded (see latin.zig).
//!
//! The Bible is made from the English database: every English Bible row whose verse has
//! a Latin counterpart becomes a Latin row with the same id and topics. So the
//! topics need no Latin keywords, and a verse seen in one language counts as
//! seen in the other.
//!
//! Matching numbers do not prove matching text, so `data/vulgate_map.tsv` lists
//! the chapters that the two Bibles divide differently, with the pairs that were
//! checked by eye. Where in doubt, a verse is left out.
//!
//! The Vulgate comes from eBible.org: one verse per line, `JOH 3:16 text`.

const std = @import("std");
const Io = std.Io;
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;
const db = @import("db.zig");
const latin_texts = @import("latin.zig");

const verse_map = @embedFile("vulgate_map.tsv");

const Book = struct { code: []const u8, english: []const u8, latin: []const u8 };

fn b(code: []const u8, english: []const u8, latin: []const u8) Book {
    return .{ .code = code, .english = english, .latin = latin };
}

pub const books = [_]Book{
    b("GEN", "Genesis", "Genesis"),
    b("EXO", "Exodus", "Exodus"),
    b("LEV", "Leviticus", "Leviticus"),
    b("NUM", "Numbers", "Numeri"),
    b("DEU", "Deuteronomy", "Deuteronomium"),
    b("JOS", "Josue", "Iosue"),
    b("JDG", "Judges", "Iudicum"),
    b("RUT", "Ruth", "Ruth"),
    b("1SA", "1 Kings", "I Regum"),
    b("2SA", "2 Kings", "II Regum"),
    b("1KI", "3 Kings", "III Regum"),
    b("2KI", "4 Kings", "IV Regum"),
    b("1CH", "1 Paralipomenon", "I Paralipomenon"),
    b("2CH", "2 Paralipomenon", "II Paralipomenon"),
    b("EZR", "1 Esdras", "I Esdr\u{e6}"),
    b("NEH", "2 Esdras", "II Esdr\u{e6}"),
    b("TOB", "Tobias", "Tobias"),
    b("JDT", "Judith", "Iudith"),
    b("EST", "Esther", "Esther"),
    b("JOB", "Job", "Iob"),
    b("PSA", "Psalms", "Psalmus"),
    b("PRO", "Proverbs", "Proverbia"),
    b("ECC", "Ecclesiastes", "Ecclesiastes"),
    b("SOL", "Canticle of Canticles", "Canticum Canticorum"),
    b("WIS", "Wisdom", "Sapientia"),
    b("SIR", "Ecclesiasticus", "Ecclesiasticus"),
    b("ISA", "Isaias", "Isaias"),
    b("JER", "Jeremias", "Ieremias"),
    b("LAM", "Lamentations", "Lamentationes"),
    b("BAR", "Baruch", "Baruch"),
    b("EZE", "Ezechiel", "Ezechiel"),
    b("DAN", "Daniel", "Daniel"),
    b("HOS", "Osee", "Osee"),
    b("JOE", "Joel", "Io\u{eb}l"),
    b("AMO", "Amos", "Amos"),
    b("OBA", "Abdias", "Abdias"),
    b("JON", "Jonas", "Ionas"),
    b("MIC", "Micheas", "Mich\u{e6}as"),
    b("NAH", "Nahum", "Nahum"),
    b("HAB", "Habacuc", "Habacuc"),
    b("ZEP", "Sophonias", "Sophonias"),
    b("HAG", "Aggeus", "Agg\u{e6}us"),
    b("ZEC", "Zacharias", "Zacharias"),
    b("MAL", "Malachias", "Malachias"),
    b("1MA", "1 Machabees", "I Machab\u{e6}orum"),
    b("2MA", "2 Machabees", "II Machab\u{e6}orum"),
    b("MAT", "Matthew", "Matth\u{e6}us"),
    b("MAR", "Mark", "Marcus"),
    b("LUK", "Luke", "Lucas"),
    b("JOH", "John", "Ioannes"),
    b("ACT", "Acts", "Actus Apostolorum"),
    b("ROM", "Romans", "ad Romanos"),
    b("1CO", "1 Corinthians", "I ad Corinthios"),
    b("2CO", "2 Corinthians", "II ad Corinthios"),
    b("GAL", "Galatians", "ad Galatas"),
    b("EPH", "Ephesians", "ad Ephesios"),
    b("PHI", "Philippians", "ad Philippenses"),
    b("COL", "Colossians", "ad Colossenses"),
    b("1TH", "1 Thessalonians", "I ad Thessalonicenses"),
    b("2TH", "2 Thessalonians", "II ad Thessalonicenses"),
    b("1TI", "1 Timothy", "I ad Timotheum"),
    b("2TI", "2 Timothy", "II ad Timotheum"),
    b("TIT", "Titus", "ad Titum"),
    b("PHM", "Philemon", "ad Philemonem"),
    b("HEB", "Hebrews", "ad Hebr\u{e6}os"),
    b("JAM", "James", "Iacobi"),
    b("1PE", "1 Peter", "I Petri"),
    b("2PE", "2 Peter", "II Petri"),
    b("1JO", "1 John", "I Ioannis"),
    b("2JO", "2 John", "II Ioannis"),
    b("3JO", "3 John", "III Ioannis"),
    b("JUD", "Jude", "Iud\u{e6}"),
    b("REV", "Apocalypse", "Apocalypsis"),
};

fn bookByEnglish(name: []const u8) ?*const Book {
    for (&books) |*book| {
        if (std.mem.eql(u8, book.english, name)) return book;
    }
    return null;
}

fn bookByCode(code: []const u8) ?usize {
    for (books, 0..) |book, i| {
        if (std.mem.eql(u8, book.code, code)) return i;
    }
    return null;
}

// ------------------------------------------------------------- the download

const text_file = "latVUC_vpl.txt";
const max_text = 20_000_000;

/// The Bible text inside the downloaded ZIP, with its checksum verified.
pub fn readZip(gpa: Allocator, io: Io, zip_path: []const u8) ![]u8 {
    var file = try Dir.cwd().openFile(io, zip_path, .{});
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);

    var entries = try std.zip.Iterator.init(&reader);
    while (try entries.next()) |entry| {
        var name_buf: [256]u8 = undefined;
        if (entry.filename_len > name_buf.len) continue;
        const name = try entry.getFilename(&reader, &name_buf, .{});
        if (!std.mem.eql(u8, name, text_file)) continue;
        if (entry.uncompressed_size > max_text) return error.DamagedVulgate;
        var out: Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try entry.extractTo(&reader, &out.writer);
        if (std.hash.Crc32.hash(out.written()) != entry.crc32) return error.DamagedVulgate;
        return out.toOwnedSlice();
    }
    return error.DamagedVulgate;
}

/// Verses by "CODE c:v". The keys and texts point into the file's bytes.
pub const Vulgate = struct {
    verses: std.StringHashMap([]const u8),
    books_found: usize,

    pub fn deinit(v: *Vulgate) void {
        v.verses.deinit();
    }

    /// Fails on any line that is not a verse of a known book.
    pub fn parse(gpa: Allocator, file: []const u8) !Vulgate {
        var v: Vulgate = .{ .verses = .init(gpa), .books_found = 0 };
        errdefer v.deinit();
        var seen: [books.len]bool = @splat(false);
        const body = if (std.mem.startsWith(u8, file, "\u{feff}")) file[3..] else file;
        var lines = std.mem.splitScalar(u8, body, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trimEnd(u8, raw, " \r");
            if (line.len == 0) continue;
            if (line.len < 8 or line[3] != ' ') return error.DamagedVulgate;
            const book = bookByCode(line[0..3]) orelse return error.DamagedVulgate;
            const space = std.mem.indexOfScalarPos(u8, line, 4, ' ') orelse return error.DamagedVulgate;
            _ = parseVerseNumber(line[4..space]) orelse return error.DamagedVulgate;
            const entry = try v.verses.getOrPut(line[0..space]);
            if (entry.found_existing) return error.DamagedVulgate;
            entry.value_ptr.* = line[space + 1 ..];
            if (!seen[book]) v.books_found += 1;
            seen[book] = true;
        }
        return v;
    }

    fn get(v: *const Vulgate, code: []const u8, chapter: u32, verse: u32) ?[]const u8 {
        var buf: [32]u8 = undefined;
        const key = std.fmt.bufPrint(&buf, "{s} {d}:{d}", .{ code, chapter, verse }) catch return null;
        return v.verses.get(key);
    }
};

const VerseNumber = struct { chapter: u32, verse: u32 };

fn parseVerseNumber(s: []const u8) ?VerseNumber {
    const colon = std.mem.indexOfScalar(u8, s, ':') orelse return null;
    return .{
        .chapter = std.fmt.parseInt(u32, s[0..colon], 10) catch return null,
        .verse = std.fmt.parseInt(u32, s[colon + 1 ..], 10) catch return null,
    };
}

// ----------------------------------------------------------------- pairing

/// The Latin verse number paired with the English verse `name` ("Psalms 9:2",
/// in chapter "Psalms 9", reading `text`), or null to leave it out.
fn latinVerse(map: []const u8, name: []const u8, chapter: []const u8, verse: u32, text: []const u8) ?u32 {
    var doubtful = false;
    var lines = std.mem.splitScalar(u8, map, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, '\t');
        const first = fields.next() orelse continue;
        if (std.mem.eql(u8, first, "chapter")) {
            if (std.mem.eql(u8, fields.next() orelse continue, chapter)) doubtful = true;
        } else if (std.mem.eql(u8, first, name)) {
            const number = fields.next() orelse return null;
            if (std.mem.eql(u8, number, "-")) return null;
            // The words guard against another verse with the same number
            // (the English Psalm 113 numbers its two halves separately).
            if (!startsIgnoringMarks(text, fields.rest())) return null;
            return std.fmt.parseInt(u32, number, 10) catch null;
        }
    }
    return if (doubtful) null else verse;
}

fn startsIgnoringMarks(text: []const u8, words: []const u8) bool {
    var i: usize = 0;
    for (text) |c| {
        if (i == words.len) break;
        if (c == db.christ_on or c == db.christ_off) continue;
        if (c != words[i]) return false;
        i += 1;
    }
    return i == words.len;
}

/// Build the Latin database from the English one. Returns the new file and the
/// number of quotes in it.
pub fn latinDatabase(gpa: Allocator, english: []const u8, vulgate: *const Vulgate) !struct { []u8, usize } {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, db.header ++ "\n");
    var count: usize = 0;
    var labels: std.ArrayList(u8) = .empty;
    defer labels.deinit(gpa);

    const suffix = " (Douay-Rheims)";
    var lines = std.mem.splitScalar(u8, english, '\n');
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        const id = f.next() orelse continue;
        if (!std.mem.eql(u8, f.next() orelse continue, "dr")) continue;
        const tags = f.next() orelse continue;
        const ref = f.next() orelse continue;
        if (!std.mem.endsWith(u8, ref, suffix)) continue;
        const name = ref[0 .. ref.len - suffix.len]; // "1 John 4:16"
        const space = std.mem.lastIndexOfScalar(u8, name, ' ') orelse continue;
        const book = bookByEnglish(name[0..space]) orelse continue;
        const number = parseVerseNumber(name[space + 1 ..]) orelse continue;
        const colon = std.mem.indexOfScalarPos(u8, name, space, ':').?;

        const verse = latinVerse(verse_map, name, name[0..colon], number.verse, f.rest()) orelse continue;
        const latin = vulgate.get(book.code, number.chapter, verse) orelse continue;

        const row = try std.fmt.allocPrint(gpa, "{s}\tdr\t{s}\t{s} {d}:{d} (Vulgata Clementina)\t", .{ id, tags, book.latin, number.chapter, verse });
        defer gpa.free(row);
        try out.appendSlice(gpa, row);
        try appendText(gpa, &out, if (std.mem.eql(u8, book.code, "SOL")) try withoutSpeakers(&labels, gpa, latin) else latin);
        try out.append(gpa, '\n');
        count += 1;
    }
    return .{ try out.toOwnedSlice(gpa), count };
}

/// Editions of the Song of Songs mark who is speaking. The names are not part
/// of the text.
const speakers = [_][]const u8{ "Chorus Adolescentularum ", "Chorus ", "Sponsus ", "Sponsa " };

/// `text` without speaker names, in `buf`. A name is only a label when a
/// capital letter follows it.
fn withoutSpeakers(buf: *std.ArrayList(u8), gpa: Allocator, text: []const u8) ![]const u8 {
    buf.clearRetainingCapacity();
    var i: usize = 0;
    next: while (i < text.len) {
        if (i == 0 or text[i - 1] == ' ') {
            for (speakers) |name| {
                const after = i + name.len;
                if (after < text.len and std.mem.startsWith(u8, text[i..], name) and std.ascii.isUpper(text[after])) {
                    i = after;
                    continue :next;
                }
            }
        }
        try buf.append(gpa, text[i]);
        i += 1;
    }
    return buf.items;
}

/// The verse without the `[` `]` that mark poetry, and without control
/// characters.
fn appendText(gpa: Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    const start = out.items.len;
    for (text) |c| {
        if (c == '[' or c == ']' or c < 0x20 or c == 0x7F) continue;
        if (c == ' ' and (out.items.len == start or out.items[out.items.len - 1] == ' ')) continue;
        try out.append(gpa, c);
    }
    while (out.items.len > start and out.items[out.items.len - 1] == ' ') _ = out.pop();
}

/// What the download must yield before the database is saved.
pub const Requirements = struct {
    books: usize = 73,
    /// The Clementine Vulgate here has 35,809 verses.
    verses: usize = 35_809,
    quotes: usize = 9_700,
    ccc: latin_texts.CccRequirements = .{},
    trent: latin_texts.TrentRequirements = .{},
};

/// Read the Latin downloads and write `<data>/quotes-la.tsv`. On
/// `error.IncompleteBuild` nothing is changed and `out` says why.
pub fn build(gpa: Allocator, io: Io, data: []const u8, english: []const u8, out: *Io.Writer, need: Requirements) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const zip_path = try std.fmt.allocPrint(arena, "{s}/raw/latin/vulgate.zip", .{data});
    const file = readZip(arena, io, zip_path) catch |e| {
        try out.print("Latin Bible: cannot read {s} ({s}). Run `dkscripture fetch --latin -f`.\n", .{ zip_path, @errorName(e) });
        return error.IncompleteBuild;
    };
    var vulgate = Vulgate.parse(arena, file) catch |e| switch (e) {
        error.DamagedVulgate => {
            try out.writeAll("Latin Bible: the text is damaged or has changed its format.\n");
            return error.IncompleteBuild;
        },
        else => return e,
    };
    if (vulgate.books_found < need.books or vulgate.verses.count() < need.verses) {
        try out.print("Latin Bible: incomplete ({d} books, {d} verses).\n", .{ vulgate.books_found, vulgate.verses.count() });
        return error.IncompleteBuild;
    }

    const bible, const count = try latinDatabase(arena, english, &vulgate);
    if (count < need.quotes) {
        try out.print("Latin Bible: only {d} quotes, expected at least {d}.\n", .{ count, need.quotes });
        return error.IncompleteBuild;
    }

    var rows: std.ArrayList(u8) = .empty;
    try rows.appendSlice(arena, bible);
    const trent_dir = try std.fmt.allocPrint(arena, "{s}/raw/latin/trent", .{data});
    if (Dir.cwd().access(io, trent_dir, .{})) {
        try latin_texts.addTrent(arena, io, data, &rows, out, need.trent);
    } else |_| {}

    const ccc_index = try std.fmt.allocPrint(arena, "{s}/raw/latin/ccc/index_lt.htm", .{data});
    if (Dir.cwd().access(io, ccc_index, .{})) {
        try latin_texts.addCcc(arena, io, data, &rows, english, out, need.ccc);
    } else |_| {}

    const final = try std.fmt.allocPrint(arena, "{s}/quotes-la.tsv", .{data});
    const part = try std.fmt.allocPrint(arena, "{s}.part", .{final});
    errdefer Dir.cwd().deleteFile(io, part) catch {};
    try Dir.cwd().writeFile(io, .{ .sub_path = part, .data = rows.items });
    try Dir.rename(Dir.cwd(), part, Dir.cwd(), final, io);
    try out.print("Latin Bible: {d} quotes. Wrote {s}\n", .{ count, final });
}

// -------------------------------------------------------------------- tests

const testing = std.testing;

/// A ZIP holding one uncompressed file. `crc` overrides the true checksum.
fn storedZip(gpa: Allocator, name: []const u8, body: []const u8, crc: ?u32) ![]u8 {
    var z: Io.Writer.Allocating = .init(gpa);
    defer z.deinit();
    const w = &z.writer;
    const sum = crc orelse std.hash.Crc32.hash(body);
    const size: u32 = @intCast(body.len);
    const name_len: u16 = @intCast(name.len);

    try w.writeAll("PK\x03\x04");
    for ([_]u16{ 20, 0, 0, 0, 0 }) |x| try w.writeInt(u16, x, .little);
    for ([_]u32{ sum, size, size }) |x| try w.writeInt(u32, x, .little);
    for ([_]u16{ name_len, 0 }) |x| try w.writeInt(u16, x, .little);
    try w.writeAll(name);
    try w.writeAll(body);

    const directory: u32 = @intCast(z.written().len);
    try w.writeAll("PK\x01\x02");
    for ([_]u16{ 20, 20, 0, 0, 0, 0 }) |x| try w.writeInt(u16, x, .little);
    for ([_]u32{ sum, size, size }) |x| try w.writeInt(u32, x, .little);
    for ([_]u16{ name_len, 0, 0, 0, 0 }) |x| try w.writeInt(u16, x, .little);
    for ([_]u32{ 0, 0 }) |x| try w.writeInt(u32, x, .little);
    try w.writeAll(name);
    const directory_size: u32 = @as(u32, @intCast(z.written().len)) - directory;

    try w.writeAll("PK\x05\x06");
    for ([_]u16{ 0, 0, 1, 1 }) |x| try w.writeInt(u16, x, .little);
    for ([_]u32{ directory_size, directory }) |x| try w.writeInt(u32, x, .little);
    try w.writeInt(u16, 0, .little);
    return z.toOwnedSlice();
}

const sample_vulgate = "\u{feff}JOH 3:16 Sic enim Deus dilexit mundum.\r\nPSA 22:1 Psalmus David. [Dominus regit me.]\r\n";
const sample_english = "# header\n" ++
    "aaaa\tdr\tlove\tJohn 3:16 (Douay-Rheims)\t\x01For God so loved the world.\x02\n" ++
    "bbbb\tdr\thope\tPsalms 22:1 (Douay-Rheims)\tA psalm for David. The Lord ruleth me.\n" ++
    "cccc\tdr\thope\tJohn 99:1 (Douay-Rheims)\tNo such Latin verse.\n" ++
    "dddd\ttrent\thope\tCatechism of the Council of Trent\tNot the Bible.\n";

test "latin rows keep the english id and topics" {
    var vulgate = try Vulgate.parse(testing.allocator, sample_vulgate);
    defer vulgate.deinit();
    try testing.expectEqual(@as(usize, 2), vulgate.books_found);
    const rows, const count = try latinDatabase(testing.allocator, sample_english, &vulgate);
    defer testing.allocator.free(rows);
    try testing.expectEqual(@as(usize, 2), count);
    try testing.expectEqualStrings(db.header ++ "\n" ++
        "aaaa\tdr\tlove\tIoannes 3:16 (Vulgata Clementina)\tSic enim Deus dilexit mundum.\n" ++
        "bbbb\tdr\thope\tPsalmus 22:1 (Vulgata Clementina)\tPsalmus David. Dominus regit me.\n", rows);
}

test "speaker labels are removed from the Song of Songs only" {
    var vulgate = try Vulgate.parse(testing.allocator, "SOL 1:3 Chorus Adolescentularum Trahe me. Sponsus Veni, sponsa mea. Sponsa et ego.\nJOH 3:29 Sponsus Est qui habet sponsam.\n");
    defer vulgate.deinit();
    const english = "a\tdr\tlove\tCanticle of Canticles 1:3 (Douay-Rheims)\tDraw me.\n" ++
        "b\tdr\tlove\tJohn 3:29 (Douay-Rheims)\tHe that hath the bride.\n";
    const rows, _ = try latinDatabase(testing.allocator, english, &vulgate);
    defer testing.allocator.free(rows);
    try testing.expect(std.mem.indexOf(u8, rows, "\tTrahe me. Veni, sponsa mea. Sponsa et ego.\n") != null);
    try testing.expect(std.mem.indexOf(u8, rows, "\tSponsus Est qui habet sponsam.\n") != null);
}

test "all 73 books are mapped once" {
    try testing.expectEqual(@as(usize, 73), books.len);
    for (books, 0..) |book, i| {
        try testing.expectEqual(@as(?usize, i), bookByCode(book.code));
        try testing.expectEqualStrings(book.code, bookByEnglish(book.english).?.code);
    }
}

test "doubtful chapters pair only the checked verses" {
    const map = "chapter\tPsalms 9\nPsalms 9:2\t3\tI will\nPsalms 9:4\t-\n";
    try testing.expectEqual(@as(?u32, 3), latinVerse(map, "Psalms 9:2", "Psalms 9", 2, "I will praise"));
    try testing.expectEqual(@as(?u32, 3), latinVerse(map, "Psalms 9:2", "Psalms 9", 2, "\x01I wi\x02ll praise"));
    // Same number, different verse.
    try testing.expectEqual(@as(?u32, null), latinVerse(map, "Psalms 9:2", "Psalms 9", 2, "For thy mercy"));
    try testing.expectEqual(@as(?u32, null), latinVerse(map, "Psalms 9:3", "Psalms 9", 3, "Not listed"));
    try testing.expectEqual(@as(?u32, null), latinVerse(map, "Psalms 9:4", "Psalms 9", 4, "Omitted"));
    try testing.expectEqual(@as(?u32, 5), latinVerse(map, "Psalms 90:5", "Psalms 90", 5, "Another chapter"));
}

test "the verse map pairs known shifted verses" {
    try testing.expectEqual(@as(?u32, 8), latinVerse(verse_map, "Judith 4:7", "Judith 4", 7, "And all the people cried to the Lord with great earnestness"));
    try testing.expectEqual(@as(?u32, 21), latinVerse(verse_map, "Psalms 113:13", "Psalms 113", 13, "He hath blessed all that fear the Lord, both little and great."));
    try testing.expectEqual(@as(?u32, null), latinVerse(verse_map, "Ecclesiasticus 1:1", "Ecclesiasticus 1", 1, "All wisdom"));
    try testing.expectEqual(@as(?u32, null), latinVerse(verse_map, "Matthew 16:4", "Matthew 16", 4, "A wicked and adulterous"));
    try testing.expectEqual(@as(?u32, null), latinVerse(verse_map, "Isaias 45:23", "Isaias 45", 23, "I have sworn by myself"));
    try testing.expectEqual(@as(?u32, 5), latinVerse(verse_map, "Tobias 7:6", "Tobias 7", 6, "And when he was speaking many good things of him"));
    try testing.expectEqual(@as(?u32, 16), latinVerse(verse_map, "John 3:16", "John 3", 16, "For God so loved"));
}

test "damaged Vulgate text is rejected" {
    for ([_][]const u8{
        "<html>Service unavailable</html>\n",
        "XXX 1:1 Unknown book.\n",
        "JOH 3 No verse number.\n",
        "JOH 3:16 Once.\nJOH 3:16 Twice.\n",
        "JOH 3:16 Fine.\nJOH\n",
    }) |file| try testing.expectError(error.DamagedVulgate, Vulgate.parse(testing.allocator, file));
}

test "the zip is read and its checksum verified" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const p = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/v.zip", .{tmp.sub_path});

    const good = try storedZip(testing.allocator, text_file, sample_vulgate, null);
    defer testing.allocator.free(good);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "v.zip", .data = good });
    const text = try readZip(testing.allocator, testing.io, p);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(sample_vulgate, text);

    for ([_]struct { []const u8, u32 }{ .{ text_file, 1 }, .{ "other.txt", std.hash.Crc32.hash(sample_vulgate) } }) |bad| {
        const zip = try storedZip(testing.allocator, bad[0], sample_vulgate, bad[1]);
        defer testing.allocator.free(zip);
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "v.zip", .data = zip });
        try testing.expectError(error.DamagedVulgate, readZip(testing.allocator, testing.io, p));
    }
}

test "an incomplete Latin build keeps the old database" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buf: [128]u8 = undefined;
    const data = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    try tmp.dir.createDirPath(testing.io, "raw/latin");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "quotes-la.tsv", .data = "old" });
    const zip = try storedZip(testing.allocator, text_file, sample_vulgate, null);
    defer testing.allocator.free(zip);

    var log: [1024]u8 = undefined;
    var w = Io.Writer.fixed(&log);
    const small: Requirements = .{ .books = 2, .verses = 2, .quotes = 2 };

    // No ZIP, a cut-off ZIP, and each requirement not met.
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, sample_english, &w, small));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/vulgate.zip", .data = zip[0 .. zip.len / 2] });
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, sample_english, &w, small));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/vulgate.zip", .data = zip });
    for ([_]Requirements{
        .{ .books = 3, .verses = 2, .quotes = 2 },
        .{ .books = 2, .verses = 3, .quotes = 2 },
        .{ .books = 2, .verses = 2, .quotes = 3 },
    }) |need| try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, sample_english, &w, need));

    const kept = try tmp.dir.readFileAlloc(testing.io, "quotes-la.tsv", testing.allocator, .limited(1024));
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("old", kept);

    // A downloaded but damaged Latin CCC also stops the build.
    try tmp.dir.createDirPath(testing.io, "raw/latin/ccc");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "raw/latin/ccc/index_lt.htm", .data = "<html>error</html>" });
    const with_ccc = sample_english ++ "c\tccc\tlove\tCCC \u{a7}7\tSeven.\n";
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, with_ccc, &w, small));
    const still = try tmp.dir.readFileAlloc(testing.io, "quotes-la.tsv", testing.allocator, .limited(1024));
    defer testing.allocator.free(still);
    try testing.expectEqualStrings("old", still);
    try tmp.dir.deleteTree(testing.io, "raw/latin/ccc");

    // So does an incomplete Latin Trent download.
    try tmp.dir.createDirPath(testing.io, "raw/latin/trent");
    w.end = 0;
    try testing.expectError(error.IncompleteBuild, build(testing.allocator, testing.io, data, sample_english, &w, small));
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "Latin Trent") != null);
    try tmp.dir.deleteTree(testing.io, "raw/latin/trent");

    w.end = 0;
    try build(testing.allocator, testing.io, data, sample_english, &w, small);
    const made = try tmp.dir.readFileAlloc(testing.io, "quotes-la.tsv", testing.allocator, .limited(4096));
    defer testing.allocator.free(made);
    try testing.expect(std.mem.indexOf(u8, made, "Ioannes 3:16") != null);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "quotes-la.tsv.part", .{}));
}
