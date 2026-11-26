# dkscripture spec: `--latin`

Status (2026-11-26): **the Latin Bible and the Latin CCC are implemented.**
Latin Trent is **blocked on a clean source text.**

Latin CCC (`src/latin.zig`, `parse.Ccc` with `latin = true`):
- Built only on the user's machine; never committed or built in.
- Needs the English CCC (`fetch`) for ids and topics; pairs by paragraph number.
- Requires all 2865 paragraphs and whole pages, and that 90% of English CCC
  quotes find Latin; otherwise nothing is written.
- Checked: with equal paragraph numbers the two editions' footnote counts agree
  in 67.5% of paragraphs, against about 36% when shifted by one; no region fits
  better shifted. On the build of 2026-11-26, 1818 of 1844 quotes paired.
- References read `CCE §n`.

Latin Trent: in the 1851 scan, 13% of words in the question sections are not in
a list made from the Vulgate and words repeated in the scan, a mix of errors and
rare forms. At least 1.1% look like typical misreadings (c for e). Errors cannot
be reliably told from valid Latin, so it is not shown. To unblock: a typed
transcription, a much better scan, or a Latin spelling dictionary plus a way to
check against a second independent scan.

How the Bible works (`src/vulgate.zig`):
- `data/quotes-la.tsv` is built in. Each row copies the id and topics of an
  English row, so history is shared and no Latin topic keywords are needed.
- References use Latin book names: `Ioannes 3:16 (Vulgata Clementina)`.
- `data/vulgate_map.tsv` lists 20 chapters where only checked verses pair, and
  single verses with no exact twin. 25 English quotes are left out.
- Poetry brackets and the speaker names in the Song of Songs are removed.
- No red letters yet.
- The build requires all 73 books and 35,809 verses, checks the ZIP checksum,
  and writes nothing if anything is missing.

## Downloading (implemented 2026-11-26, `src/latin.zig`)

    dkscripture fetch --latin [-f]

- Saves `raw/latin/vulgate.zip`, `raw/latin/trent.txt` and
  `raw/latin/ccc/*.htm` (index and linked pages) in the data directory.
- Downloads only Latin, then rebuilds `quotes-la.tsv`. It does not touch the
  English sources or database.
- Uses the same downloader as the English sources (`src/download.zig`): HTTPS
  only; time, stall and size limits; `.part` files that are checked before being
  renamed; damaged cached files replaced; only missing files retried. Good files
  from a failed run are kept.
- Existing good files are skipped unless `-f` is given.
- The checks catch error pages and cut-off files by structure and size. They do
  not prove the text is correct.

## Goal
`--latin` shows quotes in Latin. All current behaviour stays the same without it.

    dkscripture --latin
    dkscripture --latin dr ccc
    dkscripture --latin -t mercy all

`--latin` works with source names, `all`, `-t` and the colour flags.

## Sources and rights

| Source | Latin text | Rights | Ship in the program? |
|---|---|---|---|
| Bible | Clementine Vulgate, eBible.org `latVUC` | Public domain (stated in the download) | Yes |
| Trent | *Catechismus ad parochos*, 1851 printing, archive.org `bub_gb_Ay1MAAAAYAAJ` | 1566 text, public domain | Yes, after checking the scan's added matter (below) |
| CCC | *Catechismus Catholicae Ecclesiae*, editio typica (1997), vatican.va `archive/catechism_lt/` | **Copyright Libreria Editrice Vaticana. Not public domain.** | No, unless permission is obtained |

The vatican.va Latin index page is marked "Copyright © Libreria Editrice
Vaticana", as are the English pages. This spec treats the CCC as copyrighted
unless there is written permission or another authoritative basis.

**CCC rule (adopted: the owner asked for the download option, 2026-11-26):**
Latin CCC is available only after the user downloads it to their own machine
with `fetch --latin`. It is not committed or compiled in. This does not by
itself settle personal-use rights. The English CCC follows the same rule: it is not
committed or compiled in, and users get it with `fetch`.

## Prerequisites (all done, 2026-11-26)
1. Book names are correct (BIB-01), so English and Latin verses can be matched.
2. An incomplete build no longer overwrites a database (FET-03). The Latin
   build must follow the same rule.
3. History is saved on a fresh install (CLI-01).

## Requirements

### Data
- Latin has its own database, `quotes-la.tsv`, in the same five-column format,
  with the same version line.
  A user-built copy in the data directory takes priority, as for English.
- **Bible:** the source is one verse per line (`JOH 3:16 text`). Map its 73
  book codes to the English book names, so references and topics line up. In a
  trial comparison, 23 of 35,771 English verse numbers had no Latin
  counterpart (22 in Psalms), and Psalms had 48 Latin-only numbers. These need
  a reviewed exception table; matching numbers alone do not prove matching text.
- The source marks some passages with `[` `]`; decide whether to strip them.
- **Topics:** the English keyword stems do not work on Latin. Bible and CCC rows
  take the topics of the English row with the same verse or paragraph number.
  A Latin row with no English counterpart is omitted.
- **Trent:** paragraph numbers cannot be relied on to match the English OCR.
  Either add Latin topic stems or build a reviewed section mapping.
- **Trent OCR:** a sample of the 1851 scan was largely clean, with some errors
  (e.g. `confirmalionem`, `sludio`). Another scan (1871) was much worse.
  Editorial headings, question titles and footnotes must be removed. Only the
  catechism text itself may be used, not the later editor's added matter.
- **CCC:** the Latin HTML differs completely from the English
  (`<p align="left"><b>27</b> text`, with quotations in following
  `<blockquote>` elements). It needs its own parser, which must keep those
  continuations.

### Behaviour
- Topic titles stay in English at first.
- References identify the source: e.g. `Ioannes 3:16 (Vulgata Clementina)`.
- Never substitute English silently. If a source has no Latin data, say so and
  say how to get it.
- Random weighting stays Bible 50%, each catechism 25%, among the sources that
  have Latin data for the chosen topic.
- Recent history: a verse seen in one language counts as seen in the other, so
  ids must be based on source and verse or paragraph, not on the text.
- Words of Christ in red: English now uses `data/words_of_christ.tsv`, which
  lists exact English words. Latin needs its own table with the same verse keys
  and Latin words. A verse not listed is shown without red.
- Output must display `æ`, `œ` and other UTF-8 correctly and wrap by character.

## Acceptance tests
- John 3:16 and 1 Corinthians 13:4 resolve to the right Latin text.
- Every book code maps to exactly one English book.
- A fixture for each new parser, including a CCC paragraph with a blockquote
  and a Trent page with a footnote and a running header.
- `--latin` with missing Latin data gives a clear message and a nonzero exit.
- English output is unchanged by the addition.

## Open decisions
1. Will permission be sought for the CCC?
2. Latin or English topic titles and book names?
3. Should `--latin` ever show both languages together? (Not in this spec.)
