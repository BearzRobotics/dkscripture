# dkscripture spec: `--latin`

Status: **the Latin Bible, Trent and CCC are implemented.**

Latin CCC (`src/latin.zig`, `parse.Ccc` with `latin = true`):
- Built only on the user's machine; never committed or built in.
- Needs the English CCC (`fetch`) for ids and topics; pairs by paragraph number.
- Requires all 2865 paragraphs and whole pages, and that 90% of English CCC
  quotes find Latin; otherwise nothing is written.
- Checked: with equal paragraph numbers the two editions' footnote counts agree
  in 67.5% of paragraphs, against about 36% when shifted by one; no region fits
  better shifted. On the build of 2026-11-26, 1818 of 1844 quotes paired.
- References read `CCE §n`.

Latin Trent (`parse.romanCatechism`, `latin.verifiedTrent`), download-only:
- Source: 27 pages of Biblia Clerus, which credits the 1989 Rodriguez edition
  (Libreria Editrice Vaticana and University of Navarra). Rights in that edition
  are unconfirmed, so no text is committed. Sections below 100 (a 1761 letter)
  and all headings are skipped.
- Candidates: the opening sentences (120-650 bytes) of each paragraph that has
  only plain letters and punctuation.
- Approval (`tools/verify_latin_trent.py`): every 3-word run must occur in scans
  from at least 2 publication years. On 2026-11-26, with 53 archive.org text
  files from 37 years, 552 of 1061 candidates passed; 272 matched a topic.
- `data/latin_trent_verified.txt` holds SHA-256 fingerprints of
  "reference<TAB>text". Anything not listed is never shown.
- Needs all 27 pages, whole and distinct, and 99% of listed excerpts.
- Limits: punctuation and capitals are not checked, some spelling differences
  are ignored (j/i, y/i, ae/e and a few more), and printings that copied each
  other can share a mistake.
- An 1851 scan was tried first and rejected as too error-ridden.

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

| Source | Latin text | Rights | In the repository and program? |
|---|---|---|---|
| Bible | Clementine Vulgate, eBible.org `latVUC` | Public domain (stated in the download) | Yes |
| Trent | Roman Catechism, clerus.org (1989 edition) | 1566 text is public domain; rights in the 1989 edition are unconfirmed | No: download-only; only fingerprints are kept |
| CCC | Editio typica (1997), vatican.va `archive/catechism_lt/` | Copyright Libreria Editrice Vaticana | No: download-only |

The vatican.va pages are marked "Copyright (c) Libreria Editrice Vaticana".
The CCC, English and Latin, is treated as copyrighted unless there is written
permission or another authoritative basis. Download-only limits distribution;
it does not by itself settle personal-use rights.

## Behaviour
- Latin has its own database, `quotes-la.tsv`, in the same format and with the
  same version line as the English one. A user-built copy takes priority.
- Topic titles stay in English. Book names in Bible references are Latin.
- English is never substituted. A source without Latin data says how to get it.
- Random weighting stays Bible 2 to 1 against each catechism, among the sources
  that have Latin quotes for the topic.
- History is shared between languages for the Bible and the CCC (same ids).
  Latin Trent has its own ids, as its excerpts do not match English ones.
- No red letters in Latin yet. That needs its own checked table.

## Open decisions
1. Will permission be sought for the CCC, or for the 1989 Trent edition?
2. Latin topic titles?
3. Should `--latin` ever show both languages together? (Not in this spec.)
