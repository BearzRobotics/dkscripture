//! Turns the raw source documents into quote files.
//!
//! Every quote file is plain text, one quote per line: `reference<TAB>text`.
//! Adding a new source later (saints, Church Fathers, ...) only needs another
//! file in that format, see `sources` in main.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Quotes = std.ArrayList(u8);

/// Append one `reference<TAB>text` line. Tabs/newlines inside are flattened.
fn addQuote(gpa: Allocator, out: *Quotes, ref: []const u8, text: []const u8) !void {
    try out.appendSlice(gpa, ref);
    try out.append(gpa, '\t');
    for (text) |c| try out.append(gpa, if (c == '\t' or c == '\n' or c == '\r') ' ' else c);
    try out.append(gpa, '\n');
}

/// A hand-written source: `reference<TAB>text` lines. Blank lines and lines
/// starting with `#` are ignored. Both parts are cleaned like any other source.
/// Fails on the first other line, whose number is stored in `bad_line`.
pub fn customQuotes(gpa: Allocator, text: []const u8, bad_line: *usize) ![]u8 {
    var out: Quotes = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.trim(u8, line, " \t").len == 0 or line[0] == '#') continue;
        bad_line.* = n;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.BadLine;
        const ref = try squash(gpa, line[0..tab]);
        defer gpa.free(ref);
        const quote = try squash(gpa, line[tab + 1 ..]);
        defer gpa.free(quote);
        if (ref.len == 0 or quote.len == 0) return error.BadLine;
        try addQuote(gpa, &out, ref, quote);
    }
    return out.toOwnedSlice(gpa);
}

/// Collapse whitespace runs to single spaces and trim the ends. Control
/// characters are removed, so no source can send escape sequences to the
/// terminal or forge the red-letter markers.
fn squash(gpa: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var pending_space = false;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (std.ascii.isWhitespace(c)) {
            pending_space = out.items.len != 0;
            continue;
        }
        if (c < 0x20 or c == 0x7F) continue;
        // U+0080..U+009F, the C1 controls, are C2 80..C2 9F in UTF-8.
        if (c == 0xC2 and i + 1 < s.len and s[i + 1] >= 0x80 and s[i + 1] <= 0x9F) {
            i += 1;
            continue;
        }
        if (pending_space) try out.append(gpa, ' ');
        pending_space = false;
        try out.append(gpa, c);
    }
    return out.toOwnedSlice(gpa);
}

/// Closing quotation marks and brackets that may follow a full stop. Latin
/// pages put a space before a closing guillemet.
const closers = [_][]const u8{ "\"", "'", ")", "]", "\u{2019}", "\u{201D}", " \u{bb}", "\u{bb}" };

/// Words whose full stop does not end a sentence. Single capitals (initials,
/// "A.D.") are treated the same way.
const abbreviations = [_][]const u8{ "St", "SS", "cf", "Cf", "v", "vv", "e.g", "i.e", "Mt", "Fr", "Dr", "Mr", "vs", "ch", "chap", "no", "p", "pp", "viz" };

fn isAbbreviation(before: []const u8) bool {
    var start = before.len;
    while (start > 0 and (std.ascii.isAlphabetic(before[start - 1]) or before[start - 1] == '.')) start -= 1;
    const word = before[start..];
    if (word.len == 1 and std.ascii.isUpper(word[0])) return true;
    for (abbreviations) |a| {
        if (std.mem.eql(u8, word, a)) return true;
    }
    return false;
}

/// If a sentence ends with the punctuation at `s[i]`, the length up to and
/// including any closing quotes; otherwise null.
fn sentenceEnd(s: []const u8, i: usize) ?usize {
    if (s[i] != '.' and s[i] != '?' and s[i] != '!') return null;
    if (s[i] == '.' and isAbbreviation(s[0..i])) return null;
    var j = i + 1;
    more: while (true) {
        for (closers) |c| {
            if (std.mem.startsWith(u8, s[j..], c)) {
                j += c.len;
                continue :more;
            }
        }
        break;
    }
    if (j == s.len) return j;
    if (s[j] != ' ' or j + 1 >= s.len) return null;
    const next = s[j + 1 ..];
    if (next[0] == '.') return null;
    if (!std.ascii.isLower(next[0])) return j;
    // A lowercase word next means the sentence goes on (". . . guards"),
    // except that the CCC pages often print a new sentence's "The" as "the".
    const ellipsis = std.mem.endsWith(u8, std.mem.trimEnd(u8, s[0..i], " "), ".");
    return if (!ellipsis and std.mem.startsWith(u8, next, "the ")) j else null;
}

/// The longest prefix of `s` that ends a sentence and is `min` to `max` bytes
/// long. Returns null if there is none, so a quote never stops mid-sentence.
fn clipToSentence(s: []const u8, min: usize, max: usize) ?[]const u8 {
    var best: ?[]const u8 = null;
    for (0..@min(s.len, max)) |i| {
        const end = sentenceEnd(s, i) orelse continue;
        if (end >= min and end <= max) best = s[0..end];
    }
    return best;
}

// ---------------------------------------------------------------- Douay-Rheims

/// Project Gutenberg #1581. Verse lines look like `1:1. In the beginning...`
/// and chapters start with `Genesis Chapter 1`. Footnote paragraphs have no
/// verse number and are skipped.
pub fn douayRheims(gpa: Allocator, text: []const u8) ![]u8 {
    var out: Quotes = .empty;
    errdefer out.deinit(gpa);

    var book: []const u8 = "";
    var verse: std.ArrayList(u8) = .empty;
    defer verse.deinit(gpa);
    var verse_ref: []const u8 = ""; // "c:v", slice into `text`

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        // The licence that follows the Bible is not part of it.
        if (std.mem.startsWith(u8, raw, "*** END OF THE PROJECT GUTENBERG")) break;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) {
            try flushVerse(gpa, &out, book, verse_ref, &verse);
            verse_ref = "";
            continue;
        }
        if (verse_ref.len > 0) {
            try verse.append(gpa, ' ');
            try verse.appendSlice(gpa, line);
            continue;
        }
        if (parseChapterHeader(line)) |b| {
            book = b;
            continue;
        }
        if (parseVerseStart(line)) |v| {
            verse_ref = v.ref;
            verse.clearRetainingCapacity();
            try verse.appendSlice(gpa, v.text);
        }
    }
    try flushVerse(gpa, &out, book, verse_ref, &verse);
    return out.toOwnedSlice(gpa);
}

/// How many different books have chapter headers in the Bible text.
pub fn bookCount(text: []const u8) usize {
    var count: usize = 0;
    var book: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const b = parseChapterHeader(std.mem.trim(u8, raw, " \t\r")) orelse continue;
        if (!std.mem.eql(u8, b, book)) count += 1;
        book = b;
    }
    return count;
}

fn flushVerse(gpa: Allocator, out: *Quotes, book: []const u8, ref: []const u8, verse: *std.ArrayList(u8)) !void {
    defer verse.clearRetainingCapacity();
    if (ref.len == 0 or book.len == 0) return;
    const plain = try squash(gpa, verse.items);
    defer gpa.free(plain);
    const name = try std.fmt.allocPrint(gpa, "{s} {s}", .{ book, ref });
    defer gpa.free(name);
    // The limits apply to the text alone, not to the red markers. Short sayings
    // of Our Lord in the reviewed table are kept as well.
    if (plain.len > 450 or (plain.len < 60 and !hasWordsOfChrist(name))) return;
    const t = try markWordsOfChrist(gpa, name, plain);
    defer gpa.free(t);
    const r = try std.fmt.allocPrint(gpa, "{s} (Douay-Rheims)", .{name});
    defer gpa.free(r);
    try addQuote(gpa, out, r, t);
}

fn parseChapterHeader(line: []const u8) ?[]const u8 {
    const i = std.mem.lastIndexOf(u8, line, " Chapter ") orelse return null;
    const num = line[i + " Chapter ".len ..];
    if (num.len == 0) return null;
    for (num) |c| if (!std.ascii.isDigit(c)) return null;
    const book = line[0..i];
    // "Genesis", "Canticle of Canticles" or "1 Kings". Anything with other
    // punctuation or digits is a verse or a note, not a header.
    var name = book;
    if (name.len > 2 and name[0] >= '1' and name[0] <= '4' and name[1] == ' ') name = name[2..];
    for (name) |c| {
        if (!std.ascii.isAlphabetic(c) and c != ' ') return null;
    }
    return book;
}

const Verse = struct { ref: []const u8, text: []const u8 };

fn parseVerseStart(line: []const u8) ?Verse {
    var i: usize = 0;
    while (i < line.len and std.ascii.isDigit(line[i])) i += 1;
    if (i == 0 or i >= line.len or line[i] != ':') return null;
    i += 1;
    const vstart = i;
    while (i < line.len and std.ascii.isDigit(line[i])) i += 1;
    if (i == vstart or i + 1 >= line.len or line[i] != '.') return null;
    // A few verses in the source have no space after the number.
    var text_start = i + 1;
    if (line[text_start] == ' ') {
        text_start += 1;
    } else if (!std.ascii.isUpper(line[text_start])) {
        return null;
    }
    return .{ .ref = line[0..i], .text = line[text_start..] };
}

// ---------------------------------------------- Words of Christ in the Gospels

/// The Douay-Rheims text has no quotation marks, and guessing the speaker put
/// other people's words in red. So the words to colour are listed verse by
/// verse in this reviewed table. A verse that is not listed is never coloured.
const christ_table = @embedFile("words_of_christ.tsv");

/// The spans listed for one verse ("John 3:16"), in order.
const ListedWords = struct {
    verse: []const u8,
    lines: std.mem.SplitIterator(u8, .scalar) = std.mem.splitScalar(u8, christ_table, '\n'),

    fn next(it: *ListedWords) ?[]const u8 {
        while (it.lines.next()) |line| {
            if (line.len > it.verse.len and line[it.verse.len] == '\t' and std.mem.startsWith(u8, line, it.verse)) {
                return line[it.verse.len + 1 ..];
            }
        }
        return null;
    }
};

fn hasWordsOfChrist(verse: []const u8) bool {
    var it: ListedWords = .{ .verse = verse };
    return it.next() != null;
}

/// `text` with `christ_on`/`christ_off` around the listed words. A span that
/// does not occur in the text (a changed source) is left uncoloured.
fn markWordsOfChrist(gpa: Allocator, verse: []const u8, text: []const u8) ![]u8 {
    const db = @import("db.zig");
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var done: usize = 0;
    var spans: ListedWords = .{ .verse = verse };
    while (spans.next()) |words| {
        const at = std.mem.indexOfPos(u8, text, done, words) orelse continue;
        try out.appendSlice(gpa, text[done..at]);
        try out.append(gpa, db.christ_on);
        try out.appendSlice(gpa, words);
        try out.append(gpa, db.christ_off);
        done = at + words.len;
    }
    try out.appendSlice(gpa, text[done..]);
    return out.toOwnedSlice(gpa);
}

// ------------------------------------------------- Catechism of the Council of Trent

/// archive.org OCR text of the McHugh & Callan translation (1923).
/// OCR noise is filtered out by only keeping paragraphs whose every word is
/// a word seen in the Douay-Rheims text or at least three times in the
/// catechism itself (OCR errors are almost always one-offs).
pub fn trent(gpa: Allocator, raw_text: []const u8, dr_text: []const u8) ![]u8 {
    const text = try asciiQuotes(gpa, raw_text);
    defer gpa.free(text);
    var heading: std.ArrayList(u8) = .empty;
    defer heading.deinit(gpa);
    var known = std.StringHashMap(void).init(gpa);
    defer freeKeys(gpa, &known);
    var counts = std.StringHashMap(u32).init(gpa);
    defer {
        var it = counts.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        counts.deinit();
    }

    try addWords(gpa, dr_text, &known, null);
    try addWords(gpa, text, null, &counts);
    var cit = counts.iterator();
    while (cit.next()) |e| {
        if (e.value_ptr.* >= 3 and !known.contains(e.key_ptr.*)) {
            try known.put(try gpa.dupe(u8, e.key_ptr.*), {});
        }
    }

    var out: Quotes = .empty;
    errdefer out.deinit(gpa);

    // Join lines into paragraphs first: telling a heading from a running page
    // header needs to see what follows it.
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var blocks: std.ArrayList([]const u8) = .empty;

    var block: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (true) {
        const maybe = lines.next();
        const line = if (maybe) |l| std.mem.trim(u8, l, " \t\r") else "";
        if (maybe == null or line.len == 0) {
            if (block.items.len > 0) try blocks.append(arena, try squash(arena, block.items));
            block.clearRetainingCapacity();
            if (maybe == null) break;
            continue;
        }
        // Re-join words hyphenated across lines ("admir- able").
        if (block.items.len > 0 and block.items[block.items.len - 1] == '-' and
            block.items.len > 1 and std.ascii.isAlphabetic(block.items[block.items.len - 2]) and
            std.ascii.isLower(line[0]))
        {
            _ = block.pop();
        } else if (block.items.len > 0) {
            try block.append(arena, ' ');
        }
        try block.appendSlice(arena, line);
    }

    for (blocks.items, 0..) |b, i| {
        if (isCapsLine(b) and !isRunningHeader(b, blocks.items[i + 1 ..])) {
            try noteHeading(gpa, b, &known, &heading);
        }
        try considerTrent(gpa, &out, b, &known, &heading);
    }
    return out.toOwnedSlice(gpa);
}

/// A short line without lowercase letters: a heading or a page header.
fn isCapsLine(s: []const u8) bool {
    if (s.len < 8 or s.len > 90) return false;
    var letters: usize = 0;
    for (s) |c| {
        if (std.ascii.isLower(c)) return false;
        if (std.ascii.isUpper(c)) letters += 1;
    }
    return letters * 2 > s.len;
}

/// Page headers repeat the chapter title at the top of a page. They carry a
/// page number (often misread) or interrupt a sentence.
fn isRunningHeader(s: []const u8, following: []const []const u8) bool {
    for (s) |c| {
        if (std.ascii.isDigit(c)) return true;
    }
    if (std.mem.startsWith(u8, s, "IN GENERAL")) return true;
    for (following[0..@min(following.len, 8)]) |next| {
        // What follows a later title says nothing about this one.
        if (isCapsLine(next)) return false;
        if (next.len < 40) continue;
        var has_lower = false;
        for (next) |c| has_lower = has_lower or std.ascii.isLower(c);
        if (has_lower) return std.ascii.isLower(next[0]);
    }
    return false;
}

fn freeKeys(gpa: Allocator, m: *std.StringHashMap(void)) void {
    var it = m.keyIterator();
    while (it.next()) |k| gpa.free(k.*);
    m.deinit();
}

/// Lowercased alphabetic words of `text` go into `set` and/or are counted.
fn addWords(gpa: Allocator, text: []const u8, set: ?*std.StringHashMap(void), counts: ?*std.StringHashMap(u32)) !void {
    var i: usize = 0;
    var buf: [64]u8 = undefined;
    while (i < text.len) {
        while (i < text.len and !std.ascii.isAlphabetic(text[i])) i += 1;
        const start = i;
        while (i < text.len and std.ascii.isAlphabetic(text[i])) i += 1;
        const w = text[start..i];
        if (w.len == 0 or w.len > buf.len) continue;
        const lower = std.ascii.lowerString(&buf, w);
        if (set) |s| {
            if (!s.contains(lower)) try s.put(try gpa.dupe(u8, lower), {});
        }
        if (counts) |c| {
            if (c.getPtr(lower)) |p| {
                p.* += 1;
            } else try c.put(try gpa.dupe(u8, lower), 1);
        }
    }
}

/// Curly quotes -> ASCII so OCR'd prose passes the plain-text filter.
fn asciiQuotes(gpa: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < s.len) {
        if (std.mem.startsWith(u8, s[i..], "\u{201C}") or std.mem.startsWith(u8, s[i..], "\u{201D}")) {
            try out.append(gpa, '"');
            i += 3;
        } else if (std.mem.startsWith(u8, s[i..], "\u{2018}") or std.mem.startsWith(u8, s[i..], "\u{2019}")) {
            try out.append(gpa, '\'');
            i += 3;
        } else {
            try out.append(gpa, s[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(gpa);
}

fn allKnown(s: []const u8, known: *std.StringHashMap(void)) bool {
    var i: usize = 0;
    var buf: [64]u8 = undefined;
    while (i < s.len) {
        while (i < s.len and !std.ascii.isAlphabetic(s[i])) i += 1;
        const start = i;
        while (i < s.len and std.ascii.isAlphabetic(s[i])) i += 1;
        const w = s[start..i];
        if (w.len == 0) continue;
        if (w.len > buf.len) return false;
        if (w.len == 1 and std.mem.indexOfScalar(u8, "aAIO", w[0]) == null) return false;
        if (!known.contains(std.ascii.lowerString(&buf, w))) return false;
    }
    return true;
}

/// Remember a section title such as "HUMILITY AND POVERTY OF CHRIST". A title
/// that cannot be read, or a new chapter, clears the old one: a quote with no
/// section is better than one under the wrong section.
fn noteHeading(gpa: Allocator, caps: []const u8, known: *std.StringHashMap(void), heading: *std.ArrayList(u8)) !void {
    const s = std.mem.trim(u8, caps, "\" ");
    heading.clearRetainingCapacity();
    for (s) |c| {
        if (!(std.ascii.isUpper(c) or c == ' ' or c == '-' or c == ',')) return;
    }
    if (!allKnown(s, known)) return;
    for ([_][]const u8{ "ARTICLE", "PART", "CHAPTER" }) |w| {
        if (std.mem.startsWith(u8, s, w)) return;
    }
    var start_of_word = true;
    for (s) |c| {
        try heading.append(gpa, if (start_of_word) c else std.ascii.toLower(c));
        start_of_word = c == ' ' or c == '-';
    }
}

/// Punctuation that only comes from a misread page.
fn hasOcrDamage(s: []const u8) bool {
    if (std.mem.count(u8, s, "\"") % 2 != 0) return true;
    if (std.mem.count(u8, s, "(") != std.mem.count(u8, s, ")")) return true;
    for ([_][]const u8{ " ?", " !", " ;", " :", " ,", " . ", ".?", "?.", ",.", ".,", ";?", ",,", "''", "--" }) |bad| {
        if (std.mem.indexOf(u8, s, bad) != null) return true;
    }
    return false;
}

fn considerTrent(gpa: Allocator, out: *Quotes, s: []const u8, known: *std.StringHashMap(void), heading: *std.ArrayList(u8)) !void {
    if (s.len < 120) return;
    if (!std.ascii.isUpper(s[0]) or !std.ascii.isLower(s[1])) return;

    // Only plain prose: letters, spaces and ordinary punctuation. This also
    // drops anything with footnote numbers.
    for (s) |c| {
        const ok = std.ascii.isAlphabetic(c) or c == ' ' or std.mem.indexOfScalar(u8, ",.;:?!'-()\"", c) != null;
        if (!ok) return;
    }
    if (!allKnown(s, known)) return;

    const clipped = clipToSentence(s, 120, 650) orelse return;
    if (hasOcrDamage(clipped)) return;
    const ref = if (heading.items.len > 0)
        try std.fmt.allocPrint(gpa, "Catechism of the Council of Trent: {s}", .{heading.items})
    else
        try gpa.dupe(u8, "Catechism of the Council of Trent");
    defer gpa.free(ref);
    try addQuote(gpa, out, ref, clipped);
}

// --------------------------------------------- the Roman Catechism in Latin

/// The first numbered section of the Catechism. Lower numbers belong to a
/// letter of 1761 printed before it.
const first_section = 100;

/// Excerpts from one Biblia Clerus page of the Latin Roman Catechism, as
/// `Catechismus Romanus N<TAB>text` lines: the opening sentences of each
/// paragraph of section N. Headings are a modern editor's and are left out.
///
/// The text has scanning errors, so these are only candidates: latin.zig keeps
/// the ones that were checked against old printings.
pub fn romanCatechism(gpa: Allocator, html: []const u8, out: *Quotes) !void {
    // The text lies between the first and last horizontal rules.
    const first = std.ascii.findIgnoreCase(html, "<hr>") orelse return;
    var end = first + 4;
    while (std.ascii.findIgnoreCasePos(html, end + 1, "<hr>")) |next| end = next;
    const body = html[first + 4 .. @max(first + 4, end)];

    var section: u32 = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        if (body[i] != '<') continue;
        const rest = body[i..];
        if (std.ascii.startsWithIgnoreCase(rest, "<br")) {
            try romanExcerpt(gpa, body[start..i], section, out);
            start = i;
        } else if (std.ascii.startsWithIgnoreCase(rest, "<h") and rest.len > 2 and std.ascii.isDigit(rest[2])) {
            try romanExcerpt(gpa, body[start..i], section, out);
            const close = std.ascii.findIgnoreCasePos(body, i, "</h") orelse break;
            i = std.mem.indexOfScalarPos(u8, body, close, '>') orelse break;
            start = i + 1;
        } else if (std.ascii.startsWithIgnoreCase(rest, "<b>")) {
            const close = std.ascii.findIgnoreCasePos(body, i, "</b>") orelse continue;
            const number = std.mem.trim(u8, body[i + 3 .. close], " \r\n\t");
            const n = std.fmt.parseInt(u32, number, 10) catch continue;
            try romanExcerpt(gpa, body[start..i], section, out);
            section = n;
            i = close + 3;
            start = i + 1;
        }
    }
    try romanExcerpt(gpa, body[@min(start, body.len)..], section, out);
}

fn romanExcerpt(gpa: Allocator, html: []const u8, section: u32, out: *Quotes) !void {
    if (section < first_section) return;
    const text = (try htmlToText(gpa, html)) orelse return;
    defer gpa.free(text);
    if (text.len < 120 or !std.ascii.isUpper(text[0])) return;
    const clipped = clipOutsideQuotes(text, 120, 650) orelse return;
    // Anything else is a modern citation, a stray mark or a misreading.
    for (clipped) |c| {
        if (!(std.ascii.isAlphabetic(c) or c == ' ' or std.mem.indexOfScalar(u8, ",.;:?!'-()\"", c) != null)) return;
    }
    if (hasOcrDamage(clipped)) return;
    const ref = try std.fmt.allocPrint(gpa, "Catechismus Romanus {d}", .{section});
    defer gpa.free(ref);
    try addQuote(gpa, out, ref, clipped);
}

// ----------------------------------------------------------------------- CCC

/// All page file names (`__P2.HTM`, ...) linked from the table of contents.
pub fn cccPageNames(gpa: Allocator, index_html: []const u8) ![][]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer names.deinit(gpa);
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, index_html, pos, "__P")) |i| {
        var j = i + 3;
        while (j < index_html.len and (std.ascii.isAlphanumeric(index_html[j]))) j += 1;
        pos = j;
        if (!std.mem.startsWith(u8, index_html[j..], ".HTM")) continue;
        const name = index_html[i .. j + 4];
        var dup = false;
        for (names.items) |n| {
            if (std.mem.eql(u8, n, name)) dup = true;
        }
        if (!dup) try names.append(gpa, name);
    }
    return names.toOwnedSlice(gpa);
}

const last_paragraph = 2865;

/// Extracts the numbered paragraphs from Vatican IntraText pages, which must
/// be given in order.
///
/// A paragraph starts with a block `<p ...>` whose text begins with its number.
/// Numbers only increase, which tells them from numbered lists. A paragraph
/// that stops mid-sentence ("St. Augustine says:") continues in the quotation
/// blocks that follow.
pub const Ccc = struct {
    /// The pages of the Latin typical edition, which are marked up differently:
    /// quotations are in `<blockquote>`, and quotes are `<<guillemets>>`.
    latin: bool = false,
    /// The number of the last paragraph seen.
    last: u32 = 0,
    /// How many different paragraphs were found, kept or not.
    found: usize = 0,
    text: std.ArrayList(u8) = .empty,
    open: bool = false,

    pub fn deinit(c: *Ccc, gpa: Allocator) void {
        c.text.deinit(gpa);
    }

    pub fn page(c: *Ccc, gpa: Allocator, html: []const u8, out: *Quotes) !void {
        var pos: usize = 0;
        var blockquotes: BlockquoteDepth = .{ .html = html };
        while (std.ascii.findIgnoreCasePos(html, pos, "<p")) |i| {
            const after = i + 2;
            if (after >= html.len or (html[after] != '>' and !std.ascii.isWhitespace(html[after]))) {
                pos = after;
                continue;
            }
            const tag_end = std.mem.indexOfScalarPos(u8, html, after, '>') orelse break;
            const end = std.ascii.findIgnoreCasePos(html, tag_end, "</p>") orelse break;
            pos = end + 4;
            const tag = html[i..tag_end];
            var body = html[tag_end + 1 .. end];
            const bold = startsBold(body);
            const quoted = std.mem.indexOf(u8, tag, "margin-left") != null or
                (c.latin and blockquotes.at(i) > 0);

            // A number after a line break starts the next paragraph.
            while (nextNumberAfterBreak(body, c.last)) |at| {
                try c.block(gpa, body[0..at], bold, quoted, out);
                body = body[at..];
            }
            try c.block(gpa, body, bold, quoted, out);
        }
        try c.flush(gpa, out);
    }

    fn block(c: *Ccc, gpa: Allocator, html: []const u8, bold: bool, quoted: bool, out: *Quotes) !void {
        var plain: []const u8 = undefined;
        const owned = (try htmlToText(gpa, html)) orelse {
            // Unreadable: better to lose the paragraph than to garble it.
            c.open = false;
            return;
        };
        defer gpa.free(owned);
        plain = owned;
        if (plain.len == 0) return;

        if (c.number(plain)) |n| {
            try c.flush(gpa, out);
            try c.start(gpa, n.value, plain[n.len..], out);
            return;
        }
        if (!c.open) return;
        // In the Latin pages a quoted hymn runs over several blocks.
        const unfinished = !isComplete(c.text.items) or (c.latin and hasOpenGuillemet(c.text.items));
        if (!bold and unfinished and (quoted or continues(c.text.items, plain))) {
            try c.text.append(gpa, ' ');
            try c.text.appendSlice(gpa, plain);
        } else {
            try c.flush(gpa, out);
        }
    }

    fn start(c: *Ccc, gpa: Allocator, n: u32, rest: []const u8, out: *Quotes) !void {
        c.last = n;
        c.found += 1;
        c.open = true;
        c.text.clearRetainingCapacity();
        // The source sometimes runs the next paragraph into this one.
        if (n >= 100 and n < last_paragraph) {
            var buf: [16]u8 = undefined;
            const marker = try std.fmt.bufPrint(&buf, " {d} ", .{n + 1});
            if (std.mem.indexOf(u8, rest, marker)) |at| {
                const next = at + marker.len;
                if (at > 0 and std.mem.indexOfScalar(u8, ".?!:\"", rest[at - 1]) != null and
                    next < rest.len and std.ascii.isUpper(rest[next]))
                {
                    try c.text.appendSlice(gpa, rest[0..at]);
                    try c.flush(gpa, out);
                    return c.start(gpa, n + 1, rest[next..], out);
                }
            }
        }
        try c.text.appendSlice(gpa, rest);
    }

    /// The paragraph number `plain` starts with, if it is the next one.
    fn number(c: *const Ccc, plain: []const u8) ?struct { value: u32, len: usize } {
        var k: usize = 0;
        while (k < plain.len and std.ascii.isDigit(plain[k])) k += 1;
        if (k == 0 or k > 4 or k >= plain.len) return null;
        const n = std.fmt.parseInt(u32, plain[0..k], 10) catch return null;
        // A few Latin paragraphs are printed "146. Sic Abraham".
        if (c.latin and plain[k] == '.') k += 1;
        if (k >= plain.len or plain[k] != ' ') return null;
        if (!follows(n, c.last)) return null;
        return .{ .value = n, .len = k + 1 };
    }

    fn flush(c: *Ccc, gpa: Allocator, out: *Quotes) !void {
        if (!c.open) return;
        c.open = false;
        if (c.latin) closeUpGuillemets(&c.text) else capitalizeSentences(c.text.items);
        const clipped = clipOutsideQuotes(c.text.items, 60, 650) orelse return;
        if (std.mem.indexOfScalar(u8, clipped, '<') != null) return;
        const name = if (c.latin) "CCE" else "CCC";
        const ref = try std.fmt.allocPrint(gpa, "{s} \u{a7}{d}", .{ name, c.last });
        defer gpa.free(ref);
        try addQuote(gpa, out, ref, clipped);
    }
};

/// Like `clipToSentence`, but a shortened text must not stop inside a
/// quotation. A whole paragraph is left as the source prints it.
fn clipOutsideQuotes(s: []const u8, min: usize, max: usize) ?[]const u8 {
    var limit = max;
    while (clipToSentence(s, min, limit)) |clipped| {
        const balanced = std.mem.count(u8, clipped, "\"") % 2 == 0 and
            std.mem.count(u8, clipped, "\u{ab}") == std.mem.count(u8, clipped, "\u{bb}");
        if (clipped.len == s.len or balanced) return clipped;
        limit = clipped.len - 1;
    }
    return null;
}

fn hasOpenGuillemet(s: []const u8) bool {
    return std.mem.count(u8, s, "\u{ab}") > std.mem.count(u8, s, "\u{bb}");
}

/// The Latin pages print spaces inside guillemets, which would let a line end
/// right after an opening mark.
fn closeUpGuillemets(text: *std.ArrayList(u8)) void {
    var kept: usize = 0;
    const s = text.items;
    for (s, 0..) |ch, i| {
        if (ch == ' ') {
            if (std.mem.endsWith(u8, s[0..kept], "\u{ab}")) continue;
            if (std.mem.startsWith(u8, s[i + 1 ..], "\u{bb}")) continue;
        }
        s[kept] = ch;
        kept += 1;
    }
    text.shrinkRetainingCapacity(kept);
}

/// The pages often print the first word of a sentence as "the", and a few
/// paragraphs start in lowercase.
fn capitalizeSentences(s: []u8) void {
    if (s.len > 0) s[0] = std.ascii.toUpper(s[0]);
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, s, pos, " the ")) |i| {
        pos = i + 1;
        if (i > 0 and sentenceEnd(s, lastMark(s[0..i]) orelse continue) == i) s[i + 1] = 'T';
    }
}

/// The punctuation that `before` ends with, looking past closing quotes.
fn lastMark(before: []const u8) ?usize {
    var end = before.len;
    more: while (true) {
        for (closers) |c| {
            if (std.mem.endsWith(u8, before[0..end], c)) {
                end -= c.len;
                continue :more;
            }
        }
        break;
    }
    return if (end == 0) null else end - 1;
}

/// Can paragraph `n` come after paragraph `last`? A few may be unreadable.
fn follows(n: u32, last: u32) bool {
    if (n < 1 or n > last_paragraph) return false;
    return last == 0 or (n > last and n <= last + 10);
}

fn isComplete(s: []const u8) bool {
    return s.len > 0 and sentenceEnd(s, lastPunctuation(s) orelse return false) == s.len;
}

/// Is the unindented block `next` the rest of the unfinished `text`?
fn continues(text: []const u8, next: []const u8) bool {
    // A sentence split between two blocks.
    if (std.ascii.isLower(next[0])) return true;
    // A quotation or list that was announced.
    const announced = std.mem.endsWith(u8, text, ":");
    return announced and (std.mem.indexOfScalar(u8, "\"'[-", next[0]) != null or
        std.mem.startsWith(u8, next, "\u{ab}"));
}

/// How many `<blockquote>` elements are open at a position. Positions must be
/// asked for in increasing order.
const BlockquoteDepth = struct {
    html: []const u8,
    pos: usize = 0,
    depth: usize = 0,

    fn at(d: *BlockquoteDepth, end: usize) usize {
        while (std.ascii.findIgnoreCasePos(d.html[0..end], d.pos, "blockquote")) |i| {
            d.pos = i + "blockquote".len;
            if (i >= 2 and std.mem.eql(u8, d.html[i - 2 .. i], "</")) {
                d.depth -|= 1;
            } else if (i >= 1 and d.html[i - 1] == '<') {
                d.depth += 1;
            }
        }
        return d.depth;
    }
};

fn lastPunctuation(s: []const u8) ?usize {
    return std.mem.lastIndexOfAny(u8, s, ".?!");
}

fn startsBold(body: []const u8) bool {
    var rest = std.mem.trimStart(u8, body, " \r\n\t");
    while (rest.len > 1 and rest[0] == '<') {
        if (std.ascii.startsWithIgnoreCase(rest, "<b>") or std.ascii.startsWithIgnoreCase(rest, "<b ")) return true;
        const close = std.mem.indexOfScalar(u8, rest, '>') orelse return false;
        rest = std.mem.trimStart(u8, rest[close + 1 ..], " \r\n\t");
    }
    return false;
}

/// Where `<br>` is followed by the number of the paragraph after `last`.
fn nextNumberAfterBreak(body: []const u8, last: u32) ?usize {
    if (last == 0) return null;
    var pos: usize = 0;
    while (std.ascii.findIgnoreCasePos(body, pos, "<br")) |i| {
        const close = std.mem.indexOfScalarPos(u8, body, i, '>') orelse return null;
        pos = close + 1;
        var at = pos;
        while (at < body.len and std.ascii.isWhitespace(body[at])) at += 1;
        var end = at;
        while (end < body.len and std.ascii.isDigit(body[end])) end += 1;
        if (end == at or end >= body.len or !std.ascii.isWhitespace(body[end])) continue;
        const n = std.fmt.parseInt(u32, body[at..end], 10) catch continue;
        if (n == last + 1) return at;
    }
    return null;
}

/// Extract the paragraphs of a single page.
pub fn cccPage(gpa: Allocator, html: []const u8, out: *Quotes) !void {
    var c: Ccc = .{};
    defer c.deinit(gpa);
    try c.page(gpa, html, out);
}

/// Tags that separate words. Others, such as `<i>`, can sit inside a word or
/// before a comma, and must not add a space.
fn isBreakingTag(tag: []const u8) bool {
    var name = tag[1..];
    if (name.len > 0 and name[0] == '/') name = name[1..];
    var n: usize = 0;
    while (n < name.len and std.ascii.isAlphanumeric(name[n])) n += 1;
    for ([_][]const u8{ "br", "p", "div", "tr", "td", "li", "ul", "ol", "blockquote", "table", "hr" }) |t| {
        if (std.ascii.eqlIgnoreCase(name[0..n], t)) return true;
    }
    return false;
}

/// Strip tags and footnote markers, decode entities, convert Windows-1252
/// bytes to UTF-8. Returns null if a character cannot be decoded.
fn htmlToText(gpa: Allocator, html: []const u8) !?[]u8 {
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);

    var i: usize = 0;
    while (i < html.len) {
        const c = html[i];
        if (c == '<') {
            const close = std.mem.indexOfScalarPos(u8, html, i, '>') orelse break;
            const tag = html[i .. close + 1];
            if (std.ascii.startsWithIgnoreCase(tag, "<sup") and (tag.len == 5 or std.ascii.isWhitespace(tag[4]))) {
                // drop footnote reference entirely
                i = if (std.ascii.findIgnoreCasePos(html, i, "</sup>")) |e| e + 6 else html.len;
                continue;
            }
            if (isBreakingTag(tag)) try raw.append(gpa, ' ');
            i = close + 1;
        } else if (c == '&') {
            var end = i + 1;
            while (end < html.len and end - i <= 10 and (std.ascii.isAlphanumeric(html[end]) or html[end] == '#')) end += 1;
            if (end > i + 1 and end < html.len and html[end] == ';') {
                if (!try appendEntity(gpa, &raw, html[i + 1 .. end])) return null;
                i = end + 1;
            } else {
                try raw.append(gpa, '&');
                i += 1;
            }
        } else if (c >= 0x80) {
            // The pages are ISO-8859-1; browsers read it as Windows-1252.
            try appendCodepoint(gpa, &raw, if (c < 0xA0) windows1252[c - 0x80] else c);
            i += 1;
        } else {
            try raw.append(gpa, c);
            i += 1;
        }
    }
    return try squash(gpa, raw.items);
}

/// Characters for bytes 0x80-0x9F; zero where there is none.
const windows1252 = [32]u21{
    0x20AC, 0,      0x201A, 0x192,  0x201E, 0x2026, 0x2020, 0x2021,
    0x2C6,  0x2030, 0x160,  0x2039, 0x152,  0,      0x17D,  0,
    0,      0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x2DC,  0x2122, 0x161,  0x203A, 0x153,  0,      0x17E,  0x178,
};

/// Control characters are left out.
fn appendCodepoint(gpa: Allocator, out: *std.ArrayList(u8), cp: u21) !void {
    if (cp == 0 or (cp < 0x20 and cp != '\t' and cp != '\n' and cp != '\r') or (cp >= 0x7F and cp <= 0x9F)) return;
    var b: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &b) catch return;
    try out.appendSlice(gpa, b[0..n]);
}

/// Names for U+00C0 to U+00FF, in order.
const latin1_names = [64][]const u8{
    "Agrave", "Aacute", "Acirc",  "Atilde", "Auml",   "Aring",  "AElig", "Ccedil",
    "Egrave", "Eacute", "Ecirc",  "Euml",   "Igrave", "Iacute", "Icirc", "Iuml",
    "ETH",    "Ntilde", "Ograve", "Oacute", "Ocirc",  "Otilde", "Ouml",  "times",
    "Oslash", "Ugrave", "Uacute", "Ucirc",  "Uuml",   "Yacute", "THORN", "szlig",
    "agrave", "aacute", "acirc",  "atilde", "auml",   "aring",  "aelig", "ccedil",
    "egrave", "eacute", "ecirc",  "euml",   "igrave", "iacute", "icirc", "iuml",
    "eth",    "ntilde", "ograve", "oacute", "ocirc",  "otilde", "ouml",  "divide",
    "oslash", "ugrave", "uacute", "ucirc",  "uuml",   "yacute", "thorn", "yuml",
};

/// False if the entity is unknown, so that no letter silently disappears.
fn appendEntity(gpa: Allocator, out: *std.ArrayList(u8), name: []const u8) !bool {
    if (name.len > 1 and name[0] == '#') {
        const hex = name[1] == 'x' or name[1] == 'X';
        var cp = std.fmt.parseInt(u21, name[if (hex) 2 else 1..], if (hex) 16 else 10) catch return false;
        if (cp >= 0x80 and cp <= 0x9F) cp = windows1252[cp - 0x80];
        try appendCodepoint(gpa, out, cp);
        return true;
    }
    const table = [_]struct { []const u8, []const u8 }{
        .{ "quot", "\"" },      .{ "amp", "&" },          .{ "lt", "<" },
        .{ "gt", ">" },         .{ "nbsp", " " },         .{ "copy", "(c)" },
        .{ "apos", "'" },       .{ "rsquo", "'" },        .{ "lsquo", "'" },
        .{ "ldquo", "\"" },     .{ "rdquo", "\"" },       .{ "laquo", "\u{ab}" },
        .{ "raquo", "\u{bb}" }, .{ "mdash", "\u{2014}" }, .{ "ndash", "\u{2013}" },
        .{ "hellip", "..." },   .{ "sect", "\u{a7}" },    .{ "middot", "\u{b7}" },
        .{ "deg", "\u{b0}" },   .{ "oelig", "\u{153}" },  .{ "OElig", "\u{152}" },
        .{ "shy", "" },
    };
    for (table) |e| {
        if (std.mem.eql(u8, e[0], name)) {
            try out.appendSlice(gpa, e[1]);
            return true;
        }
    }
    for (latin1_names, 0xC0..) |n, cp| {
        if (std.mem.eql(u8, n, name)) {
            try appendCodepoint(gpa, out, @intCast(cp));
            return true;
        }
    }
    return false;
}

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

test "douay-rheims verses" {
    const gpa = std.testing.allocator;
    const src =
        \\Genesis Chapter 1
        \\
        \\God createth Heaven and Earth, and all things therein, in six days.
        \\
        \\1:1. In the beginning God created heaven, and earth. And the earth was void
        \\and empty, and darkness was upon the face of the deep.
        \\
        \\A note without a verse number.
        \\
    ;
    const out = try douayRheims(gpa, src);
    defer gpa.free(out);
    try std.testing.expectEqualStrings(
        "Genesis 1:1 (Douay-Rheims)\tIn the beginning God created heaven, and earth. And the earth was void and empty, and darkness was upon the face of the deep.\n",
        out,
    );
}

test "ccc paragraph" {
    const gpa = std.testing.allocator;
    var out: Quotes = .empty;
    defer out.deinit(gpa);
    try cccPage(
        gpa,
        "<p class=MsoNormal>2\nThis made-up sample paragraph exists only so that the parser has something to read.<font><sup><a>4</a></sup></font> It says &quot;sample&quot;.</p>",
        &out,
    );
    try std.testing.expectEqualStrings(
        "CCC \u{a7}2\tThis made-up sample paragraph exists only so that the parser has something to read. It says \"sample\".\n",
        out.items,
    );
}

test "listed words are coloured, and only those words" {
    try expectDr(
        \\John Chapter 19
        \\
        \\19:26. When Jesus therefore had seen his mother and the disciple standing
        \\whom he loved, he saith to his mother: Woman, behold thy son.
        \\
        \\19:27. After that, he saith to the disciple: Behold thy mother. And from
        \\that hour, the disciple took her to his own.
        \\
    , "John 19:26 (Douay-Rheims)\tWhen Jesus therefore had seen his mother and the disciple standing whom he loved, he saith to his mother: \x01Woman, behold thy son.\x02\n" ++
        "John 19:27 (Douay-Rheims)\tAfter that, he saith to the disciple: Behold thy mother. And from that hour, the disciple took her to his own.\n");
}

test "a verse can have several coloured spans" {
    const got = try markWordsOfChrist(std.testing.allocator, "John 21:19", "And he saith: Follow me.");
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("And he saith: \x01Follow me.\x02", got);

    const two = try markWordsOfChrist(std.testing.allocator, "John 21:15", "x Simon, son of John, lovest thou me more than these? y Feed my lambs. z");
    defer std.testing.allocator.free(two);
    try std.testing.expectEqualStrings("x \x01Simon, son of John, lovest thou me more than these?\x02 y \x01Feed my lambs.\x02 z", two);
}

test "changed text is left uncoloured" {
    const got = try markWordsOfChrist(std.testing.allocator, "John 19:26", "Woman, see thy son.");
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("Woman, see thy son.", got);
}

test "the table matches the whole verse name" {
    try std.testing.expect(hasWordsOfChrist("John 3:16"));
    try std.testing.expect(!hasWordsOfChrist("John 3:1"));
    try std.testing.expect(!hasWordsOfChrist("1 John 3:16"));
}

test "the table lists only Gospel verses" {
    var lines = std.mem.splitScalar(u8, christ_table, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        for ([_][]const u8{ "Matthew ", "Mark ", "Luke ", "John " }) |g| {
            if (std.mem.startsWith(u8, line, g)) break;
        } else return error.NotAGospel;
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, line, "\t"));
        n += 1;
    }
    try std.testing.expect(n > 300);
}

test "the minimum length ignores red markers, but keeps listed sayings" {
    // 59 bytes: the devil's words, once kept only because they were red.
    try expectDr("Luke Chapter 4\n\n4:7. If thou therefore wilt adore before me, all shall be thine.\n", "");
    // 58 bytes, and listed.
    try expectDr(
        "Luke Chapter 6\n\n6:36. Be ye therefore merciful, as your Father also is merciful.\n",
        "Luke 6:36 (Douay-Rheims)\t\x01Be ye therefore merciful, as your Father also is merciful.\x02\n",
    );
}

fn expectDr(src: []const u8, want: []const u8) !void {
    const out = try douayRheims(std.testing.allocator, src);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(want, out);
}

fn expectCcc(html: []const u8, want: []const u8) !void {
    var out: Quotes = .empty;
    defer out.deinit(std.testing.allocator);
    try cccPage(std.testing.allocator, html, &out);
    try std.testing.expectEqualStrings(want, out.items);
}

test "no red letters outside the Gospels" {
    // In a Gospel this exact verse would be painted red.
    try expectDr(
        "Acts Chapter 9\n\n9:5. Jesus saith to him: I am he whom thou persecutest. It is hard for thee to kick.\n",
        "Acts 9:5 (Douay-Rheims)\tJesus saith to him: I am he whom thou persecutest. It is hard for thee to kick.\n",
    );
}

test "verses outside the length limits are dropped" {
    try expectDr("Genesis Chapter 1\n\n1:1. Too short.\n\n1:2. " ++ Repeated("long words ", 50).text ++ "\n", "");
}

fn expectClip(s: []const u8, min: usize, max: usize, want: ?[]const u8) !void {
    const got = clipToSentence(s, min, max);
    if (want) |w| try std.testing.expectEqualStrings(w, got orelse return error.NothingClipped) else try std.testing.expectEqual(@as(?[]const u8, null), got);
}

test "clipToSentence only returns whole sentences within the limits" {
    try expectClip("Short.", 2, 10, "Short.");
    try expectClip("A fragment that never ends:", 2, 100, null);
    try expectClip("One two. Three. Four five six.", 5, 20, "One two. Three.");
    try expectClip("no sentence end anywhere here", 5, 20, null);
    try expectClip("He said \"Go.\" Then more", 2, 100, "He said \"Go.\"");
    try expectClip("Abcdefghi. Next one here.", 2, 10, "Abcdefghi.");
    try expectClip("Abcdefghij. Next one here.", 2, 10, null);
}

test "abbreviations, initials and ellipses do not end a sentence" {
    try expectClip("It is true. So said St. Paul to them all.", 5, 25, "It is true.");
    try expectClip("It is true. See cf. Mt. Then J. said", 5, 100, "It is true.");
    try expectClip("It is true. The faith. . . guards it", 5, 100, "It is true.");
    try expectClip("It is true. the Creed says so. And more", 5, 100, "It is true. the Creed says so.");
    try expectClip("It is true. The faith. . . the guard", 5, 100, "It is true.");
}

test "ccc long paragraph is clipped at a sentence" {
    const first = Repeated("word ", 30).text ++ "end.";
    try expectCcc("<p class=MsoNormal>7\n" ++ first ++ " " ++ Repeated("More ", 120).text ++ "tail.</p>", "CCC \u{a7}7\tW" ++ first[1..] ++ "\n");
}

test "ccc Latin-1 bytes and entities become UTF-8" {
    const pad = " and this made-up ending keeps the sample long enough.";
    try expectCcc(
        "<p class=MsoNormal>8\nCaf\xe9 &eacute; &#8217; &amp; &mdash;" ++ pad ++ "</p>",
        "CCC \u{a7}8\tCaf\u{e9} \u{e9} \u{2019} & \u{2014}" ++ pad ++ "\n",
    );
}

test "ccc rejects numbers outside the Catechism" {
    const body = "\nThis sentence is long enough to be kept as a quote by the parser.</p>";
    try expectCcc("<p class=MsoNormal>0" ++ body ++ "<p class=MsoNormal>2866" ++ body, "");
    try expectCcc(
        "<p class=MsoNormal>2865" ++ body,
        "CCC \u{a7}2865\tThis sentence is long enough to be kept as a quote by the parser.\n",
    );
}

test "ccc page names" {
    const names = try cccPageNames(std.testing.allocator, "<a href=\"__P2.HTM\"></a> __PA.HTM __P2.HTM __P3.TXT __P../x.HTM");
    defer std.testing.allocator.free(names);
    try std.testing.expectEqual(@as(usize, 2), names.len);
    try std.testing.expectEqualStrings("__P2.HTM", names[0]);
    try std.testing.expectEqualStrings("__PA.HTM", names[1]);
}

const trent_words = "the grace of this holy sacrament is given to all who receive it with faith and love ";

fn expectTrent(raw: []const u8, want: []const u8) !void {
    // The second argument stands for the Bible: the list of trusted words.
    const out = try trent(std.testing.allocator, raw, trent_words);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings(want, out);
}

test "trent keeps clean prose under its heading" {
    const text = "The grace of this holy sacrament is given to all who receive it with faith and love, " ++
        "and it is given to all who receive it with love and faith.";
    try expectTrent(
        "THE HOLY SACRAMENT\n\n" ++ text ++ "\n",
        "Catechism of the Council of Trent: The Holy Sacrament\t" ++ text ++ "\n",
    );
    try expectTrent(text, "Catechism of the Council of Trent\t" ++ text ++ "\n");
}

test "trent joins hyphenated words and straightens curly quotes" {
    try expectTrent(
        "The grace of this holy sacra-\nment is given to all who receive it with faith and love, " ++
            "and it is given to all who receive it with \u{201C}love\u{201D} and faith.\n",
        "Catechism of the Council of Trent\tThe grace of this holy sacrament is given to all who receive it with faith and love, " ++
            "and it is given to all who receive it with \"love\" and faith.\n",
    );
}

test "trent drops paragraphs with OCR errors or footnote numbers" {
    const start = "The grace of this holy sacrament is given to all who receive it with faith and love, and it is given to all who receive it with ";
    try expectTrent(start ++ "lcve and faith.\n", "");
    try expectTrent(start ++ "love 12 and faith.\n", "");
}

test "numbered books are recognised" {
    try expectDr(
        "Ruth Chapter 1\n\n1 Kings Chapter 1\n\n1:1. There was a man of Ramathaimsophim, of Mount Ephraim, and his name was Elcana.\n",
        "1 Kings 1:1 (Douay-Rheims)\tThere was a man of Ramathaimsophim, of Mount Ephraim, and his name was Elcana.\n",
    );
}

test "chapter headers" {
    try std.testing.expectEqualStrings("Canticle of Canticles", parseChapterHeader("Canticle of Canticles Chapter 8").?);
    try std.testing.expectEqualStrings("4 Kings", parseChapterHeader("4 Kings Chapter 25").?);
    for ([_][]const u8{
        "1:1. As is told in Kings Chapter 3",
        "29 Kings Chapter 1",
        "5 Kings Chapter 1",
        "See, in the next. Chapter 2",
        "Genesis Chapter one",
    }) |line| try std.testing.expectEqual(@as(?[]const u8, null), parseChapterHeader(line));
}

test "the First Epistle of John is not treated as the Gospel" {
    try expectDr(
        "John Chapter 1\n\n1 John Chapter 4\n\n4:7. Jesus saith to him: I am he whom thou persecutest. It is hard for thee to kick.\n",
        "1 John 4:7 (Douay-Rheims)\tJesus saith to him: I am he whom thou persecutest. It is hard for thee to kick.\n",
    );
}

test "the high priest's words are not red" {
    const out = try douayRheims(std.testing.allocator,
        \\Matthew Chapter 26
        \\
        \\26:63. But Jesus held his peace. And the high priest said to him: I
        \\adjure thee by the living God, that thou tell us if thou be the Christ
        \\the Son of God.
        \\
    );
    defer std.testing.allocator.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "I adjure thee") != null);
    try std.testing.expect(std.mem.indexOfScalar(u8, out, '\x01') == null);
}

test "footnotes with attributes or capitals are removed" {
    const text = "This sentence is long enough to be kept as a quote by the parser.";
    try expectCcc("<p class=MsoNormal>9\n" ++ text ++ "<sup class=a>99</sup><SUP><a>7</a></SUP></p>", "CCC \u{a7}9\t" ++ text ++ "\n");
}

const filler = "this made-up filler keeps the sample paragraph long enough.";

test "paragraph numbers are found behind any markup" {
    try expectCcc(
        "<p class=MsoNormal><i>44\nAnd " ++ filler ++ "</i></p>" ++
            "<P class=MsoNormal>45 And " ++ filler ++ "</P>" ++
            "<p class=MsoNormal style='margin-left:35.4pt'>46 And " ++ filler ++ "</p>",
        "CCC \u{a7}44\t" ++ "And " ++ filler ++ "\n" ++ "CCC \u{a7}45\t" ++ "And " ++ filler ++ "\n" ++ "CCC \u{a7}46\t" ++ "And " ++ filler ++ "\n",
    );
}

test "a paragraph continues in the quotation that follows it" {
    try expectCcc(
        "<p class=MsoNormal>102\nThis invented sample paragraph stops before its quotation, which reads:<sup>64</sup></p>" ++
            "<p class=MsoNormal style='margin-left:35.4pt'>a first made-up line of the sample,</p>" ++
            "<p class=MsoNormal style='margin-left:35.4pt'>and then a second one.</p>" ++
            "<p class=MsoNormal style='margin-left:35.4pt'>A further block, which is not needed.</p>",
        "CCC \u{a7}102\t" ++ "This invented sample paragraph stops before its quotation, which reads: " ++
            "a first made-up line of the sample, and then a second one.\n",
    );
}

test "a heading ends a paragraph, which is cut back to a whole sentence" {
    const first = "This first sentence is long enough to be kept on its own as a quote.";
    try expectCcc(
        "<p class=MsoNormal>7\n" ++ first ++ " As the creed says:</p><p class=MsoNormal><b>IN BRIEF</b></p>" ++
            "<p class=MsoNormal style='margin-left:35.4pt'>Not part of it.</p>",
        "CCC \u{a7}7\t" ++ first ++ "\n",
    );
    try expectCcc("<p class=MsoNormal>7\nThis one never reaches an ending and so there is nothing that can be kept:</p>", "");
}

test "a sentence split between two blocks is joined" {
    try expectCcc(
        "<p class=MsoNormal>2069 This invented sample sentence was cut in two by the page, so its halves</p>" ++
            "<p class=MsoNormal>belong together again.</p>",
        "CCC \u{a7}2069\tThis invented sample sentence was cut in two by the page, so its halves belong together again.\n",
    );
}

test "a sentence printed with a lowercase the is capitalized" {
    try expectCcc(
        "<p class=MsoNormal>8\nThis is the first invented sample sentence. the second one follows. . . the end of it.</p>",
        "CCC \u{a7}8\tThis is the first invented sample sentence. The second one follows. . . the end of it.\n",
    );
}

test "a shortened paragraph does not stop inside a quotation" {
    const first = "This first sentence is long enough to be kept on its own as a quote.";
    const long = Repeated("And so on and on. ", 40).text;
    try expectCcc(
        "<p class=MsoNormal>7\n" ++ first ++ " He said: \"Go now. " ++ long ++ "\"</p>",
        "CCC \u{a7}7\t" ++ first ++ "\n",
    );
    // A whole paragraph with a stray mark in the source stays as printed.
    try expectCcc("<p class=MsoNormal>7\n" ++ first ++ " \"Go now.</p>", "CCC \u{a7}7\t" ++ first ++ " \"Go now.\n");
}

test "a paragraph printed with a lowercase start is capitalized" {
    try expectCcc(
        "<p class=MsoNormal>268\nthis invented sample paragraph was typed without its first capital letter.</p>",
        "CCC \u{a7}268\tThis invented sample paragraph was typed without its first capital letter.\n",
    );
}

fn expectLatinCcc(html: []const u8, want: []const u8) !void {
    var c: Ccc = .{ .latin = true };
    defer c.deinit(std.testing.allocator);
    var out: Quotes = .empty;
    defer out.deinit(std.testing.allocator);
    try c.page(std.testing.allocator, html, &out);
    try std.testing.expectEqualStrings(want, out.items);
}

test "latin ccc: numbers in bold, with or without a full stop" {
    const text = "Haec sententia ficta est ut lector aliquid legendum habeat in hoc exemplo.";
    try expectLatinCcc(
        "<p align=\"left\"><b>145</b><i> </i>" ++ text ++ "<sup>3</sup></p> <p align=\"left\"><b> 146</b>. " ++ text ++ "</p>",
        "CCE \u{a7}145\t" ++ text ++ "\n" ++ "CCE \u{a7}146\t" ++ text ++ "\n",
    );
}

test "latin ccc: a paragraph takes in the blockquote it announces" {
    try expectLatinCcc(
        "<p><b>27</b> Haec sententia ficta nuntiat id quod mox sequetur in exemplo:</p> <blockquote> <p>&laquo; Verba ficta sunt &raquo;.<sup>1</sup></p> </blockquote>" ++
            " <p><b>I. De titulo ficto</b></p>",
        "CCE \u{a7}27\tHaec sententia ficta nuntiat id quod mox sequetur in exemplo: \u{ab}Verba ficta sunt\u{bb}.\n",
    );
}

test "latin ccc: a quotation is read until it closes" {
    try expectLatinCcc(
        "<p><b>7</b> Haec sententia ficta nuntiat id quod sequitur:</p> <blockquote> <p>&laquo; Prima linea ficta.</p> <p>Altera linea ficta &raquo;.</p> </blockquote>",
        "CCE \u{a7}7\tHaec sententia ficta nuntiat id quod sequitur: \u{ab}Prima linea ficta. Altera linea ficta\u{bb}.\n",
    );
}

test "latin ccc: a shortened paragraph does not stop inside guillemets" {
    const first = "Haec prima sententia ficta satis longa est ut sola servari possit.";
    try expectLatinCcc(
        "<p><b>7</b> " ++ first ++ " Dixit: &laquo; Eamus. " ++ Repeated("Et sic porro. ", 60).text ++ "&raquo;</p>",
        "CCE \u{a7}7\t" ++ first ++ "\n",
    );
}

test "roman catechism: opening sentences under their section number" {
    const first = "Haec est prima sententia ficta quae satis longa est ut tamquam exemplum servari possit in hac probatione parvula quae nunc fit.";
    const second = "Haec est altera sententia ficta, quae item satis longa est ut tamquam exemplum alterum in hac probatione parvula servetur.";
    var out: Quotes = .empty;
    defer out.deinit(std.testing.allocator);
    try romanCatechism(std.testing.allocator, "<title>x</title>" ++ first ++ "<hr><b>8</b><br>" ++ first ++
        "<br><h2><a href=x>TITULUS FICTUS</a></h2><a name=a><b>100</b><br> " ++ first ++ "<br><br>" ++ second ++
        "<h2><a href=x>Titulus alter</a></h2>Brevis.<br><b>101</b><br>" ++ second ++ "<hr><center>" ++ first, &out);
    try std.testing.expectEqualStrings(
        "Catechismus Romanus 100\t" ++ first ++ "\nCatechismus Romanus 100\t" ++ second ++ "\nCatechismus Romanus 101\t" ++ second ++ "\n",
        out.items,
    );
}

test "roman catechism: citations and stray marks are refused" {
    // Long enough on its own, so only the ending can get a sample refused.
    const start = "Haec est sententia ficta quae satis longa est ut tamquam exemplum servari possit in hac probatione parvula " ++
        "quae nunc fit et mox finietur";
    comptime std.debug.assert(start.len >= 120);
    {
        var out: Quotes = .empty;
        defer out.deinit(std.testing.allocator);
        try romanCatechism(std.testing.allocator, "<hr><b>100</b><br>" ++ start ++ " bene.<hr>", &out);
        try std.testing.expectEqualStrings("Catechismus Romanus 100\t" ++ start ++ " bene.\n", out.items);
    }
    for ([_][]const u8{ " cf. Mt 5,3 notata.", " | signata.", " /it signata.", " ; signata.", " \"aperta." }) |end| {
        var out: Quotes = .empty;
        defer out.deinit(std.testing.allocator);
        const html = try std.mem.concat(std.testing.allocator, u8, &.{ "<hr><b>100</b><br>", start, end, "<hr>" });
        defer std.testing.allocator.free(html);
        try romanCatechism(std.testing.allocator, html, &out);
        try std.testing.expectEqualStrings("", out.items);
    }
}

test "numbered lists are not paragraphs" {
    try expectCcc(
        "<p class=MsoNormal>2051 And " ++ filler ++ "</p><p class=MsoNormal>1 This is an item in a numbered list and not a paragraph of its own.</p>" ++
            "<p class=MsoNormal>2052 And " ++ filler ++ "</p>",
        "CCC \u{a7}2051\t" ++ "And " ++ filler ++ "\n" ++ "CCC \u{a7}2052\t" ++ "And " ++ filler ++ "\n",
    );
}

test "paragraphs run together in the source are separated" {
    try expectCcc(
        "<p class=MsoNormal><i>2076 And " ++ filler ++ " 2077 The " ++ filler ++ "<br>\n2078\nAnd " ++ filler ++ "</i></p>",
        "CCC \u{a7}2076\t" ++ "And " ++ filler ++ "\n" ++ "CCC \u{a7}2077\t" ++ "The " ++ filler ++ "\n" ++ "CCC \u{a7}2078\t" ++ "And " ++ filler ++ "\n",
    );
}

test "inline tags add no space, line breaks do" {
    try expectCcc(
        "<p class=MsoNormal>8\nThe <i>Credo</i>, or <b>Cre</b>ed,<br>and " ++ filler ++ "</p>",
        "CCC \u{a7}8\t" ++ "The Credo, or Creed, and " ++ filler ++ "\n",
    );
}

test "a paragraph with an unknown character is dropped, not garbled" {
    try expectCcc("<p class=MsoNormal>8\nCaf&unknown; and " ++ filler ++ "</p>", "");
    try expectCcc("<p class=MsoNormal>8\n&iacute;&#xE9; and " ++ filler ++ "</p>", "CCC \u{a7}8\t" ++ "\u{ed}\u{e9} and " ++ filler ++ "\n");
}

test "control characters never reach a quote" {
    try expectCcc(
        "<p class=MsoNormal>8\nA&#27;]0;x&#7;B&#1;C\x1bD&#155;E and " ++ filler ++ "</p>",
        "CCC \u{a7}8\t" ++ "A]0;xBCD\u{203a}E and " ++ filler ++ "\n",
    );
    try expectDr(
        "Genesis Chapter 1\n\n1:1. In the \x1b[2J\x01beginning \xc2\x9b God created heaven, and earth, and all things.\n",
        "Genesis 1:1 (Douay-Rheims)\tIn the [2Jbeginning God created heaven, and earth, and all things.\n",
    );
}

test "custom quote files are cleaned" {
    var line: usize = 0;
    const out = try customQuotes(std.testing.allocator, "# notes\r\n\r\nSt. X\tPray\x1b[2J \x01always.\r\n", &line);
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("St. X\tPray[2J always.\n", out);
}

test "a bad line in a custom file is reported" {
    for ([_][]const u8{ "A\tgood.\nno tab here\n", "A\tgood.\n\ttext only\n", "A\tgood.\nref only\t \n" }) |text| {
        var line: usize = 0;
        try std.testing.expectError(error.BadLine, customQuotes(std.testing.allocator, text, &line));
        try std.testing.expectEqual(@as(usize, 2), line);
    }
}

test "a verse with no space after its number is read" {
    try expectDr(
        "1 Timothy Chapter 2\n\n2:13.For Adam was first formed; then Eve. And Adam was not seduced.\n",
        "1 Timothy 2:13 (Douay-Rheims)\tFor Adam was first formed; then Eve. And Adam was not seduced.\n",
    );
}

test "nothing after the end of the Bible is read" {
    try expectDr(
        "*** END OF THE PROJECT GUTENBERG EBOOK ***\nGenesis Chapter 1\n\n1:1. In the beginning God created heaven, and earth, and all things.\n",
        "",
    );
}

const trent_body = "The grace of this holy sacrament is given to all who receive it with faith and love, " ++
    "and it is given to all who receive it with love and faith.";

test "trent page headers do not become section titles" {
    const want = "Catechism of the Council of Trent: The Holy Sacrament\t" ++ trent_body ++ "\n";
    // With a page number, "IN GENERAL ...", or in the middle of a sentence.
    for ([_][]const u8{ "98 THE GRACE", "IN GENERAL US", "THE HOLY GRACE" }) |header| {
        const raw = try std.mem.concat(std.testing.allocator, u8, &.{
            "THE HOLY SACRAMENT\n\n", header, "\n\nto all who receive it with faith and love, and it is given to all\n\n", trent_body, "\n",
        });
        defer std.testing.allocator.free(raw);
        try expectTrent(raw, want);
    }
}

test "an unreadable title or a new chapter clears the old title" {
    for ([_][]const u8{ "THE HOLY ZZQX GRACE", "ARTICLE THE HOLY" }) |title| {
        const raw = try std.mem.concat(std.testing.allocator, u8, &.{ "THE HOLY SACRAMENT\n\n", title, "\n\n", trent_body, "\n" });
        defer std.testing.allocator.free(raw);
        try expectTrent(raw, "Catechism of the Council of Trent\t" ++ trent_body ++ "\n");
    }
}

test "trent paragraphs with damaged punctuation are dropped" {
    for ([_][]const u8{ " \"love.", " ?\" love.", " love.?", " (love.", " love ; and faith." }) |end| {
        const raw = try std.mem.concat(std.testing.allocator, u8, &.{ trent_body[0 .. trent_body.len - " faith.".len], end, "\n" });
        defer std.testing.allocator.free(raw);
        try expectTrent(raw, "");
    }
}
