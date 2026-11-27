# dkscripture

Quotes from the Douay-Rheims Bible, the Catechism of the Council of Trent
(McHugh & Callan, 1923) and the Catechism of the Catholic Church (Zig 0.17.0).

    zig build -p ~/.local               # installs to ~/.local/bin
    zig build install-hook -p ~/.local  # the same, and adds the login hook to ~/.bashrc

    dkscripture                    # one random quote
    dkscripture dr ccc             # one from each, on a shared random topic
    dkscripture all                # one from every source, same topic
    dkscripture -t mercy dr ccc    # pick the topic yourself
    dkscripture topics             # topics and counts per source
    dkscripture --latin            # the Bible in Latin (works with -t and the rest)

## The Catechism of the Catholic Church
The Bible and the Catechism of the Council of Trent are built in. The
Catechism of the Catholic Church (CCC) is under copyright, so it is **not**
included. To add it on your own machine:

    dkscripture fetch              # downloads all three sources and builds

It stays in your data directory. Do not redistribute it without permission.
Until then, asking for `ccc` (or `all`) tells you to run `fetch`. A random
quote comes from the Bible two times in three and from Trent otherwise; with
the CCC it is the Bible half the time and each catechism a quarter.

Add `command -v dkscripture >/dev/null && dkscripture` to `~/.bashrc` to
see one at every login.

## How it works
- The database in `data/quotes.tsv` (Bible and Trent) is compiled into the
  program, so it works at once with no download. A `quotes.tsv` in the data directory (made by
  `fetch`/`build`) takes priority over it. If another version made that file, it
  is left alone, the built-in database is used, and a warning says to rebuild.
- `fetch` (optional) saves the original texts in `~/.local/share/dkscripture/raw/`.
- `build` extracts candidate passages, tags each with up to two topics by
  keyword (see `topics` in `src/db.zig`), drops passages that match no topic,
  and writes the database `quotes.tsv`:
  `id <TAB> source <TAB> topics <TAB> reference <TAB> text`.
- `fetch` keeps only complete files: each is downloaded to a temporary name and
  checked first. If it fails, run it again; it gets only what is missing or
  damaged. If Gutenberg's main site is unavailable it uses their mirror, which
  can be slow. A full download took about 4 minutes in testing.
- `build` saves nothing, and keeps your existing database, unless every source
  is there and whole: all 73 books, the whole Trent text, every CCC page and all
  2,865 CCC paragraphs, with about the expected number of quotes. If a website
  changes its text or layout, `build` will refuse rather than guess.
- Running with several sources picks a topic all of them have, so the quotes
  go together. Recently shown quotes (last 500, `recent.txt`) are skipped.
- Words of Our Lord in the four Gospels are red (`--no-color` / `NO_COLOR`
  to turn off). The Douay-Rheims text has no quotation marks, so the exact words
  are listed in `data/words_of_christ.tsv`; nothing else is coloured. The list
  is not complete: some of His sayings are still plain. It is a reading aid, not
  an authority.

## Latin
`--latin` shows quotes in Latin. It works with `-t`, source names, `all` and the
colour options. English is never substituted.

| Source | In Latin |
|---|---|
| Bible (Clementine Vulgate) | Built in |
| Catechism of the Catholic Church | On your machine, after `dkscripture fetch` and then `dkscripture fetch --latin` |
| Catechism of the Council of Trent | On your machine, after `dkscripture fetch --latin` |

Words of Christ are not red in Latin yet. Topic names stay in English. A quote
you have seen in one language counts as seen in the other.

**Latin Trent (Roman Catechism):** the text comes from
[Biblia Clerus](https://www.clerus.org/bibliaclerusonline/de/dqd.htm), which
takes it from a 1989 scholarly edition (Libreria Editrice Vaticana and the
University of Navarra). The 1566 text is public domain; that edition may have
its own rights, so it is **download-only**: do not redistribute it.

That text has a few scanning errors. Only excerpts that were checked against old
printings are shown; the program holds their fingerprints, not their text. An
excerpt the website changes is dropped, and if more than 1% change, or a page is
missing or damaged, nothing is saved. The check covers words, not punctuation or
capitals. Its quotes have their own history and topics (from Latin keywords, in
`src/db.zig`), separate from the English Trent ones.

**Latin CCC:** paragraphs share their numbers with the English ones, and take
their topics. Long paragraphs are shortened separately in each language, so the
two excerpts may not cover the same sentences.

Each Latin Bible quote is paired with an English one and shares its topics. Where the
two Bibles number or divide verses differently, `data/vulgate_map.tsv` lists
the pairs that were checked. 25 English quotes have no verse holding just the
same text, so they have no Latin version. The pairing was checked by script and
by reading the doubtful cases, not verse by verse throughout.

`dkscripture fetch --latin` (add `-f` to download again) is optional. It saves
the sources under `raw/latin/` in the data directory and rebuilds the Latin
database. `build` also rebuilds it when the Vulgate has been downloaded.

- `vulgate.zip`: Clementine Vulgate from eBible.org (public domain)
- `trent/`: the 27 Biblia Clerus pages of the Latin Roman Catechism (see above).
  `trent-candidates.tsv` holds every excerpt read from them, **including
  unchecked ones**; it is only used to check new text.
- `ccc/`: the Latin Catechism of the Catholic Church from vatican.va.
  **Copyright Libreria Editrice Vaticana**, not public domain. It is only
  downloaded to your machine and is not part of the program.

## Tests
    zig build test                 # unit and command-line tests

Neither installs anything or touches your home directory.

## Updating the built-in database
After a change to parsing or topics, raise the version in `db.header`, then:

    dkscripture build              # after a fetch
    grep -v $'\tccc\t' ~/.local/share/dkscripture/quotes.tsv > data/quotes.tsv

The Latin database is made from the English one. After updating it:

    dkscripture fetch --latin      # uses data/quotes.tsv if you have no own database
    grep -vP '\t(ccc|trent)\t' ~/.local/share/dkscripture/quotes-la.tsv > data/quotes-la.tsv

Move your own `quotes.tsv` aside first, so the Latin copy matches the built-in
English. The second line of the first block leaves out the CCC. **Never commit CCC text.** `zig build test`
fails if `data/quotes.tsv` contains any CCC rows; use made-up text in tests.

## If something goes wrong
Errors go to stderr. The exit status is 0 on success, 1 when something could not
be done (no quote, a failed download or build, output that could not be
written) and 2 for a wrong command or option. If your own database cannot be
read, or has bad lines, a warning says so. If the history cannot be saved, you
still get your quote, with a warning.

## Adding saints / Church Fathers later
Create `fathers.tsv` in the data directory (`reference<TAB>text` per line),
uncomment the `fathers` line in `sources` in `src/main.zig`, and run
`dkscripture build`. Topic tagging applies automatically.

## Sources
- Douay-Rheims: Project Gutenberg #1581 (public domain)
- Roman Catechism: archive.org scan, OCR filtered to clean paragraphs
- Clementine Vulgate: eBible.org `latVUC` (public domain)
- Latin Roman Catechism: clerus.org (1989 edition; download-only)
- CCC: vatican.va. Copyright Libreria Editrice Vaticana. Not included in this
  repository or in the program; `fetch` downloads it for your own use.

## License
The program code is licensed under the GNU General Public License, version 2
(GPL-2.0-only); see `LICENSE`.

That license covers the code, not the texts, which keep their own status as
listed under Sources. The Catechism of the Catholic Church is not part of this
repository or the program.
