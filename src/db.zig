//! The quote database: candidate quotes are tagged with topics by keyword
//! and written to one file, `quotes.tsv`, one entry per line:
//!
//!     id <TAB> source <TAB> topic,topic <TAB> reference <TAB> text
//!
//! The first line is `header`, which carries the format version.
//!
//! Quotes with no topic match are dropped, which keeps the database to
//! passages that are actually about something. In `text`, the bytes
//! `christ_on` / `christ_off` wrap words spoken by Our Lord (shown in red).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// First line of every database that `build` writes. Raise the number whenever
/// a change to parsing or topics means old databases should be rebuilt.
pub const header = "# dkscripture database, version 3";

pub const christ_on: u8 = 0x01;
pub const christ_off: u8 = 0x02;

pub const Topic = struct {
    slug: []const u8,
    title: []const u8,
    /// Lowercase words. A trailing `*` matches any word starting with it.
    stems: []const []const u8,
};

pub const topics = [_]Topic{
    .{ .slug = "love", .title = "Love & Charity", .stems = &.{ "lov*", "charit*", "beloved", "neighbo*" } },
    .{ .slug = "faith", .title = "Faith", .stems = &.{ "faith*", "believ*", "belief", "creed" } },
    .{ .slug = "hope", .title = "Hope & Trust", .stems = &.{ "hope*", "hoped", "trust*", "confiden*" } },
    .{ .slug = "mercy", .title = "Mercy", .stems = &.{ "mercy", "mercies", "merciful*", "mercifully", "unmerciful*", "compassion*", "pity", "pitied" } },
    .{ .slug = "forgiveness", .title = "Forgiveness", .stems = &.{ "forgiv*", "pardon*", "remission", "absolv*", "absolution" } },
    .{ .slug = "repentance", .title = "Repentance & Penance", .stems = &.{ "repent*", "penance", "penit*", "contrit*", "contrition", "convert*", "conversion" } },
    .{ .slug = "sin", .title = "Sin", .stems = &.{ "sin", "sins", "sinner*", "sinned", "sinneth", "sinful", "iniquit*", "transgress*", "wickedness", "vice", "vices" } },
    .{ .slug = "prayer", .title = "Prayer", .stems = &.{ "pray*", "supplicat*", "intercess*", "petition*" } },
    .{ .slug = "humility", .title = "Humility", .stems = &.{ "humil*", "meek*", "lowly" } },
    .{ .slug = "pride", .title = "Pride", .stems = &.{ "pride", "proud", "haughty", "vainglor*", "arrogan*" } },
    .{ .slug = "suffering", .title = "Suffering & the Cross", .stems = &.{ "suffer*", "afflict*", "tribulation*", "cross", "passion", "patien*", "persecut*", "martyr*" } },
    .{ .slug = "peace", .title = "Peace", .stems = &.{ "peace*", "peaceable", "reconcil*" } },
    .{ .slug = "wisdom", .title = "Wisdom", .stems = &.{ "wisdom", "wise", "wiser", "prudent", "prudence", "understanding" } },
    .{ .slug = "truth", .title = "Truth", .stems = &.{ "truth", "truths", "truthful" } },
    .{ .slug = "justice", .title = "Justice & Righteousness", .stems = &.{ "justice", "righteous*", "justified" } },
    .{ .slug = "wealth", .title = "Riches, Poverty & Alms", .stems = &.{ "poor", "poverty", "rich", "riches", "alms*", "mammon", "treasure*", "covet*", "avarice", "wealth*" } },
    .{ .slug = "eucharist", .title = "The Eucharist", .stems = &.{ "eucharist*", "chalice", "consecrat*", "viaticum", "transubstantiat*", "sacrament", "sacraments" } },
    .{ .slug = "baptism", .title = "Baptism", .stems = &.{ "baptis*", "baptiz*", "baptized", "regenerat*" } },
    .{ .slug = "church", .title = "The Church", .stems = &.{ "church*", "apostle*", "apostolic", "pope", "pontiff", "bishop*", "hierarchy" } },
    .{ .slug = "mary", .title = "Our Lady", .stems = &.{ "mary", "virgin*", "immaculate", "theotokos", "annunciation" } },
    .{ .slug = "spirit", .title = "The Holy Spirit", .stems = &.{ "ghost", "paraclete", "comforter", "spirit", "spirits" } },
    .{ .slug = "grace", .title = "Grace", .stems = &.{ "grace", "graces", "gracious", "sanctifying", "justification" } },
    .{ .slug = "salvation", .title = "Salvation & Redemption", .stems = &.{ "salvation", "saviour", "savior", "redeem*", "redempt*", "redeemer", "ransom*" } },
    .{ .slug = "eternal", .title = "Eternal Life & Heaven", .stems = &.{ "everlasting", "eternal*", "eternity", "resurrect*", "immortal*", "heavenly", "beatific*", "glorif*" } },
    .{ .slug = "death", .title = "Death & Judgment", .stems = &.{ "death", "die", "dies", "died", "dead", "hell", "damn*", "purgator*" } },
    .{ .slug = "commandments", .title = "Commandments & Obedience", .stems = &.{ "command*", "commandment*", "law", "obey*", "obedien*", "precept*", "decalogue" } },
    .{ .slug = "family", .title = "Marriage & Family", .stems = &.{ "marriage*", "matrimon*", "spouse*", "husband*", "wife", "wives", "parents", "honour", "honor" } },
    .{ .slug = "fear", .title = "Fear of the Lord", .stems = &.{ "fear", "feareth", "fearing", "reverence", "awe" } },
    .{ .slug = "joy", .title = "Joy", .stems = &.{ "joy*", "rejoic*", "gladness", "glad" } },
    .{ .slug = "discipline", .title = "Fasting & Self-Denial", .stems = &.{ "fast", "fasting", "fasted", "fasts", "abstain", "abstinence", "temperance", "chaste", "chastely", "chastity", "mortif*", "continence" } },
    .{ .slug = "praise", .title = "Praise & Worship", .stems = &.{ "praise*", "worship*", "adore*", "adoration", "thanksgiving", "thanks", "magnif*" } },
    .{ .slug = "scripture", .title = "Scripture & Tradition", .stems = &.{ "scripture*", "tradition*", "gospel*", "prophet*" } },
    .{ .slug = "angels", .title = "Angels", .stems = &.{ "angel*", "archangel*", "cherubim", "seraphim" } },
    .{ .slug = "temptation", .title = "Temptation & Spiritual Combat", .stems = &.{ "tempt*", "devil*", "satan*", "demon*" } },
};

comptime {
    std.debug.assert(topics.len <= 64);
}

pub fn topicIndex(slug: []const u8) ?usize {
    for (topics, 0..) |t, i| {
        if (std.mem.eql(u8, t.slug, slug)) return i;
    }
    return null;
}

const longest_prefix = blk: {
    @setEvalBranchQuota(100_000);
    var longest: usize = 0;
    for (topics, latin_topics) |t, l| {
        for ([_][]const []const u8{ t.stems, l.stems }) |stems| {
            for (stems) |stem| {
                if (stem[stem.len - 1] == '*') longest = @max(longest, stem.len - 1);
            }
        }
    }
    break :blk longest;
};

/// Latin words for the same topics, in the same order, written with `i` for
/// `j`. Latin words that mean something else here are listed form by form:
/// `dilig*` would match "diligenter" (carefully), and `fidel*` the "fideles"
/// (the faithful) addressed on every page.
pub const latin_topics = [_]struct { slug: []const u8, stems: []const []const u8 }{
    .{ .slug = "love", .stems = &.{ "caritas", "caritatis", "caritati", "caritatem", "caritate", "charit*", "dilectio*", "dilectus", "dilecti", "dilectum", "diligere", "diligit", "diligunt", "diligimus", "diligamus", "diligatis", "diligas", "diliges", "dilexit", "amor", "amoris", "amorem", "amore", "amare", "amamus", "amant", "proximum", "proximi", "proximo", "proximos" } },
    .{ .slug = "faith", .stems = &.{ "fides", "fidei", "fidem", "fide", "credere", "credimus", "credo", "credit", "credunt", "credendum", "credenda", "credatur", "credant" } },
    .{ .slug = "hope", .stems = &.{ "spes", "spei", "spem", "spe", "speramus", "sperare", "sperant", "sperandum", "fiducia*", "confidere", "confidimus", "confidant", "confidentia*" } },
    .{ .slug = "mercy", .stems = &.{ "misericor*", "miseratio*", "miseretur", "miserere" } },
    .{ .slug = "forgiveness", .stems = &.{ "remissio*", "remittit", "remittuntur", "remittere", "remitti", "remitte", "remittantur", "venia", "veniae", "ignoscere", "ignoscit", "indulgenti*", "dimittere", "dimitte", "dimittit", "dimittimus", "absolutio*", "absolvit", "absolvere" } },
    .{ .slug = "repentance", .stems = &.{ "poeniten*", "paeniten*", "contriti*", "conversio*", "resipisc*" } },
    .{ .slug = "sin", .stems = &.{ "peccat*", "peccare", "peccant", "peccamus", "iniquitat*", "scelus", "sceleris", "scelere", "scelera", "scelerum", "sceleribus", "vitia", "vitiorum", "vitiis", "flagiti*" } },
    .{ .slug = "prayer", .stems = &.{ "oratio", "orationis", "orationi", "orationem", "oratione", "orationes", "orationibus", "orare", "oramus", "orat", "orant", "orandum", "orandi", "precatio*", "preces", "precibus", "precamur", "deprecat*", "invocatio*", "petitio*" } },
    .{ .slug = "humility", .stems = &.{"humil*"} },
    .{ .slug = "pride", .stems = &.{ "superbia*", "superbus", "superbi", "superbis", "superbos", "arrogan*", "elationem" } },
    .{ .slug = "suffering", .stems = &.{ "passio", "passionis", "passioni", "passionem", "passione", "patien*", "patitur", "pati", "passus", "crux", "crucis", "crucem", "cruci", "cruce", "tribulatio*", "afflict*", "persecutio*", "martyr*" } },
    .{ .slug = "peace", .stems = &.{ "pax", "pacis", "paci", "pacem", "pace", "pacific*", "reconcili*" } },
    .{ .slug = "wisdom", .stems = &.{ "sapientia*", "sapiens", "sapientis", "sapientes", "prudentia*", "prudens", "intelligentia*" } },
    .{ .slug = "truth", .stems = &.{ "veritas", "veritatis", "veritati", "veritatem", "veritate", "verax" } },
    .{ .slug = "justice", .stems = &.{ "iustitia*", "iustus", "iusti", "iustis", "iustos", "iustorum", "iustificat*", "iustificatio*" } },
    .{ .slug = "wealth", .stems = &.{ "pauper*", "divitia*", "divitiis", "dives", "divites", "divitibus", "eleemosyn*", "avaritia*", "avarus", "avari", "opes", "opibus", "thesaur*", "pecunia*" } },
    .{ .slug = "eucharist", .stems = &.{ "eucharisti*", "calix", "calicis", "calicem", "calice", "consecrat*", "viaticum", "transubstantiat*" } },
    .{ .slug = "baptism", .stems = &.{ "baptism*", "baptiz*", "regenerat*" } },
    // Not "apostolus" or "apostoli": "the Apostle" is how St. Paul is quoted.
    .{ .slug = "church", .stems = &.{ "ecclesia*", "apostolos", "apostolorum", "apostolica", "apostolicae", "apostolicam", "pontif*", "episcop*" } },
    .{ .slug = "mary", .stems = &.{ "maria", "mariae", "mariam", "virgo", "virginis", "virgini", "virginem", "virgine" } },
    .{ .slug = "spirit", .stems = &.{ "spiritus", "spiritui", "spiritum", "spiritu", "paraclet*" } },
    .{ .slug = "grace", .stems = &.{ "gratia", "gratiae", "gratiam", "sanctificans", "sanctificat*" } },
    .{ .slug = "salvation", .stems = &.{ "salus", "salutis", "saluti", "salutem", "salute", "salvator*", "salvare", "salvos", "salvi", "redemptio*", "redemptor*", "redemit", "redimere", "redempti" } },
    .{ .slug = "eternal", .stems = &.{ "aetern*", "resurrect*", "immortalit*", "immortalis", "beatitud*", "caelesti*", "coelesti*" } },
    .{ .slug = "death", .stems = &.{ "mors", "mortis", "morti", "mortem", "morte", "mortuus", "mortui", "mortuos", "mortuorum", "mori", "moritur", "inferi", "inferos", "inferorum", "inferis", "damnati*", "purgatori*" } },
    .{ .slug = "commandments", .stems = &.{ "mandatum", "mandata", "mandati", "mandato", "mandatis", "mandatorum", "praecept*", "lex", "legis", "legem", "lege", "leges", "legum", "legibus", "oboedi*", "obedi*", "obtemper*", "decalog*" } },
    .{ .slug = "family", .stems = &.{ "matrimoni*", "coniug*", "uxor*", "nupti*", "parentes", "parentum", "parentibus", "maritus", "mariti", "maritum" } },
    .{ .slug = "fear", .stems = &.{ "timor*", "timere", "timeo", "timet", "timent", "timeamus", "metus", "metum", "metu", "reverenti*" } },
    .{ .slug = "joy", .stems = &.{ "gaudi*", "gaudere", "laetiti*", "laetari", "laetantur", "iucundit*", "exsult*", "exult*" } },
    .{ .slug = "discipline", .stems = &.{ "ieiuni*", "abstinen*", "temperantia*", "castitas", "castitatis", "castitatem", "castitate", "continentia*", "mortificat*" } },
    .{ .slug = "praise", .stems = &.{ "laus", "laudis", "laudem", "laude", "laudes", "laudibus", "laudare", "laudant", "laudemus", "adorat*", "adorare", "adoramus", "cultus", "cultum", "venerati*" } },
    .{ .slug = "scripture", .stems = &.{ "scriptur*", "traditio*", "evangeli*", "prophet*", "litterae", "litteris" } },
    .{ .slug = "angels", .stems = &.{ "angel*", "archangel*", "cherubim", "seraphim" } },
    .{ .slug = "temptation", .stems = &.{ "tentatio*", "tentare", "tentamur", "tentant", "diabol*", "daemon*", "satan*" } },
};

comptime {
    @setEvalBranchQuota(100_000);
    std.debug.assert(latin_topics.len == topics.len);
    for (topics, latin_topics) |t, l| std.debug.assert(std.mem.eql(u8, t.slug, l.slug));
}

fn isOtherFast(before: []const u8, after: []const u8) bool {
    for ([_][]const u8{ "asleep", "bound", "to ", "shut", "closed", "tied", "by " }) |w| {
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, after, " "), w)) return true;
    }
    var words = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, before, " "), ' ');
    const previous = words.first();
    for ([_][]const u8{ "stand", "stood", "standeth", "hold", "held", "stick", "stuck", "made", "bound", "tied", "cleave", "cleaveth", "keep", "shut" }) |w| {
        if (std.ascii.eqlIgnoreCase(previous, w)) return true;
    }
    return false;
}

/// Maps words to topics. Built once, then used for every candidate quote.
pub const Classifier = struct {
    exact: std.StringHashMap(u64),
    prefix: std.StringHashMap(u64),

    pub fn init(gpa: Allocator) !Classifier {
        var stems: [topics.len][]const []const u8 = undefined;
        for (topics, &stems) |t, *s| s.* = t.stems;
        return initStems(gpa, &stems);
    }

    /// For Latin text.
    pub fn initLatin(gpa: Allocator) !Classifier {
        var stems: [topics.len][]const []const u8 = undefined;
        for (latin_topics, &stems) |t, *s| s.* = t.stems;
        return initStems(gpa, &stems);
    }

    fn initStems(gpa: Allocator, topic_stems: []const []const []const u8) !Classifier {
        var c: Classifier = .{
            .exact = std.StringHashMap(u64).init(gpa),
            .prefix = std.StringHashMap(u64).init(gpa),
        };
        errdefer c.deinit();
        for (topic_stems, 0..) |list, i| {
            const bit = @as(u64, 1) << @intCast(i);
            for (list) |stem| {
                if (stem[stem.len - 1] == '*') {
                    const g = try c.prefix.getOrPut(stem[0 .. stem.len - 1]);
                    g.value_ptr.* = (if (g.found_existing) g.value_ptr.* else 0) | bit;
                } else {
                    const g = try c.exact.getOrPut(stem);
                    g.value_ptr.* = (if (g.found_existing) g.value_ptr.* else 0) | bit;
                }
            }
        }
        return c;
    }

    pub fn deinit(c: *Classifier) void {
        c.exact.deinit();
        c.prefix.deinit();
    }

    /// Up to two topic indices, best first. Empty if nothing matched.
    pub fn classify(c: *const Classifier, text: []const u8) [2]?u8 {
        var score: [topics.len]u16 = @splat(0);
        var buf: [32]u8 = undefined;
        var i: usize = 0;
        while (i < text.len) {
            while (i < text.len and !std.ascii.isAlphabetic(text[i])) i += 1;
            const start = i;
            while (i < text.len and std.ascii.isAlphabetic(text[i])) i += 1;
            const w = text[start..i];
            if (w.len < 2 or w.len > buf.len) continue;
            const lw = std.ascii.lowerString(&buf, w);

            var mask: u64 = c.exact.get(lw) orelse 0;
            // "Fast asleep" and "stand fast" are not about fasting.
            if (std.mem.eql(u8, lw, "fast") and isOtherFast(text[0..start], text[i..])) mask = 0;
            var n: usize = 3;
            while (n <= @min(lw.len, longest_prefix)) : (n += 1) {
                mask |= c.prefix.get(lw[0..n]) orelse 0;
            }
            while (mask != 0) {
                const b = @ctz(mask);
                score[b] += 1;
                mask &= mask - 1;
            }
        }

        // Short passages may rest on one keyword; longer ones need two.
        var length: usize = 0;
        for (text) |byte| {
            if (byte != christ_on and byte != christ_off) length += 1;
        }
        const need: u16 = if (length < 160) 1 else 2;
        for (&score) |*sc| {
            if (sc.* < need) sc.* = 0;
        }

        var best: ?u8 = null;
        for (score, 0..) |s, k| {
            if (s > 0 and (best == null or s > score[best.?])) best = @intCast(k);
        }
        var result: [2]?u8 = .{ best, null };
        if (best) |b| {
            var second: ?u8 = null;
            for (score, 0..) |s, k| {
                if (k == b or s == 0) continue;
                if (second == null or s > score[second.?]) second = @intCast(k);
            }
            if (second) |sc| {
                if (score[sc] >= 2 or score[sc] == score[b]) result[1] = sc;
            }
        }
        return result;
    }
};

pub fn quoteId(ref: []const u8, text: []const u8) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(ref);
    h.update("|");
    var used: usize = 0;
    for (text) |c| {
        if (c == christ_on or c == christ_off) continue;
        if (used == 80) break;
        h.update(&.{c});
        used += 1;
    }
    return h.final();
}

/// Tag every `reference<TAB>text` line in `candidates` and append the ones
/// that match a topic to `out`. Returns the number kept.
pub fn addCandidates(
    gpa: Allocator,
    cl: *const Classifier,
    out: *std.ArrayList(u8),
    source_id: []const u8,
    candidates: []const u8,
) !usize {
    var kept: usize = 0;
    var lines = std.mem.splitScalar(u8, candidates, '\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const ref = line[0..tab];
        const text = line[tab + 1 ..];
        const t = cl.classify(text);
        const first = t[0] orelse continue;

        var tags: std.ArrayList(u8) = .empty;
        defer tags.deinit(gpa);
        try tags.appendSlice(gpa, topics[first].slug);
        if (t[1]) |s| {
            try tags.append(gpa, ',');
            try tags.appendSlice(gpa, topics[s].slug);
        }
        const row = try std.fmt.allocPrint(gpa, "{x:0>16}\t{s}\t{s}\t{s}\t{s}\n", .{ quoteId(ref, text), source_id, tags.items, ref, text });
        defer gpa.free(row);
        try out.appendSlice(gpa, row);
        kept += 1;
    }
    return kept;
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

test "classify" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    const t = cl.classify("Blessed are the merciful: for they shall obtain mercy.");
    try std.testing.expectEqual(@as(?u8, @intCast(topicIndex("mercy").?)), t[0]);
    const none = cl.classify("And Abram dwelt in the land of Chanaan.");
    try std.testing.expectEqual(@as(?u8, null), none[0]);
}

test "classify gives a second topic" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    const t = cl.classify("Mercy and prayer.");
    try std.testing.expectEqual(@as(?u8, @intCast(topicIndex("mercy").?)), t[0]);
    try std.testing.expectEqual(@as(?u8, @intCast(topicIndex("prayer").?)), t[1]);
}

test "long passages need two keywords" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    const filler = Repeated(" and the", 20).text;
    try std.testing.expectEqual(@as(?u8, null), cl.classify("mercy" ++ filler)[0]);
    try std.testing.expectEqual(@as(?u8, @intCast(topicIndex("mercy").?)), cl.classify("mercy mercy" ++ filler)[0]);
}

test "topic slugs are unique" {
    for (topics, 0..) |t, i| try std.testing.expectEqual(@as(?usize, i), topicIndex(t.slug));
    try std.testing.expectEqual(@as(?usize, null), topicIndex("nonsense"));
}

test "quoteId uses the reference and the first 80 bytes" {
    const base = Repeated("x", 80).text;
    try std.testing.expectEqual(quoteId("a", base ++ "one"), quoteId("a", base ++ "two"));
    try std.testing.expect(quoteId("a", base) != quoteId("b", base));
    try std.testing.expect(quoteId("a", "one") != quoteId("a", "two"));
}

test "red markers change neither ids nor topics" {
    try std.testing.expectEqual(quoteId("r", "Mercy and prayer."), quoteId("r", "\x01Mercy\x02 and prayer."));
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    // 159 bytes without the markers, so one keyword is still enough.
    const text = "mercy" ++ Repeated(" and the", 19).text ++ " a";
    try std.testing.expectEqual(@as(usize, 159), text.len);
    try std.testing.expect(cl.classify("\x01" ++ text ++ "\x02")[0] != null);
}

test "addCandidates writes database rows and drops untagged lines" {
    const gpa = std.testing.allocator;
    var cl = try Classifier.init(gpa);
    defer cl.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const kept = try addCandidates(gpa, &cl, &out, "dr", "R 1\tMercy and prayer.\nR 2\tAbram dwelt there.\nno tab\n");
    try std.testing.expectEqual(@as(usize, 1), kept);
    var want: [128]u8 = undefined;
    try std.testing.expectEqualStrings(
        try std.fmt.bufPrint(&want, "{x:0>16}\tdr\tmercy,prayer\tR 1\tMercy and prayer.\n", .{quoteId("R 1", "Mercy and prayer.")}),
        out.items,
    );
}

test "every prefix stem can match" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    try std.testing.expect(cl.classify("Transubstantiation.")[0] != null);
}

test "merchants are not mercy" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    try std.testing.expectEqual(@as(?u8, null), cl.classify("The merchants bought them.")[0]);
}

test "chastising is not fasting, and neither is being fast asleep" {
    var cl = try Classifier.init(std.testing.allocator);
    defer cl.deinit();
    for ([_][]const u8{ "I will chastise you.", "He was fast asleep.", "Stand fast.", "It will stick fast to thee." }) |s| {
        try std.testing.expectEqual(@as(?u8, null), cl.classify(s)[0]);
    }
    const discipline: ?u8 = @intCast(topicIndex("discipline").?);
    for ([_][]const u8{ "When you fast.", "A chaste life.", "They proclaimed a fast." }) |s| {
        try std.testing.expectEqual(discipline, cl.classify(s)[0]);
    }
}

test "latin topics" {
    var cl = try Classifier.initLatin(std.testing.allocator);
    defer cl.deinit();
    for ([_][2][]const u8{
        .{ "Beati misericordes, quoniam misericordiam consequentur.", "mercy" },
        .{ "Orare sine intermissione.", "prayer" },
        .{ "Baptizati sumus.", "baptism" },
        .{ "In matrimonio coniuges.", "family" },
    }) |c| {
        try std.testing.expectEqual(@as(?u8, @intCast(topicIndex(c[1]).?)), cl.classify(c[0])[0]);
    }
    // Quoting "the Apostle" (St. Paul) is not writing about the Church.
    try std.testing.expectEqual(@as(?u8, null), cl.classify("Inquit Apostolus.")[0]);
    // "Carefully" is not love, and "the faithful" are not the topic of faith.
    try std.testing.expectEqual(@as(?u8, null), cl.classify("Diligenter fideles docendi sunt.")[0]);
}
