#!/usr/bin/env python3
"""Make data/latin_trent_verified.txt: which Latin Trent excerpts can be trusted.

The program's text (Biblia Clerus) has a few scanning errors. An excerpt is
accepted only if EVERY run of three words in it also occurs in old printings
from at least two different years. Errors made by one scan are unlikely to be
repeated by another. This checks words only, not punctuation or capitals.

Only fingerprints are written, never the text.

  1. dkscripture fetch --latin
     (this saves raw/latin/trent-candidates.tsv in the data directory)
  2. Put the plain text of scanned Latin printings in one directory, each file
     named YEAR-anything.txt. The first list used the `_djvu.txt` files of the
     Latin editions on archive.org (53 of 54 downloaded files, those with a
     publication year; 37 different years).
  3. python3 -I tools/verify_latin_trent.py CANDIDATES SCANS_DIR > data/latin_trent_verified.txt
"""
import collections
import hashlib
import pathlib
import re
import sys

RUN = 3  # words
YEARS_NEEDED = 2


def words(text):
    """Words, without spelling habits that differ between printings."""
    text = re.sub(r'-\s*\n\s*', '', text)  # words split across lines
    for a, b in (('ſ', 's'), ('æ', 'ae'), ('Æ', 'Ae'), ('œ', 'oe'), ('ë', 'e')):
        text = text.replace(a, b)
    out = []
    for w in re.findall(r'[a-z]+', text.lower()):
        w = w.replace('j', 'i').replace('y', 'i')
        w = 'cum' if w == 'quum' else w
        for a, b in (('charit', 'carit'), ('nquam', 'mquam'), ('foem', 'fem'), ('coel', 'cael'),
                     ('coen', 'cen'), ('ae', 'e'), ('oe', 'e')):
            w = w.replace(a, b)
        out.append(w)
    return out


def runs(w):
    return [tuple(w[i:i + RUN]) for i in range(len(w) - RUN + 1)]


def main(candidates, scans):
    by_year = collections.defaultdict(set)
    for f in sorted(pathlib.Path(scans).glob('*.txt')):
        year = re.match(r'(\d{4})-', f.name)
        if year:
            by_year[year[1]].update(runs(words(f.read_text(encoding='utf-8', errors='replace'))))
    witnesses = collections.Counter()
    for found in by_year.values():
        witnesses.update(found)

    accepted = []
    total = 0
    for line in pathlib.Path(candidates).read_text(encoding='utf-8').split('\n'):
        if '\t' not in line:
            continue
        total += 1
        found = runs(words(line.split('\t', 1)[1]))
        if found and all(witnesses[r] >= YEARS_NEEDED for r in found):
            accepted.append(hashlib.sha256(line.encode()).hexdigest())

    print('# SHA-256 of "reference<TAB>text" for each checked Latin Trent excerpt.')
    print('# Made by tools/verify_latin_trent.py; do not edit by hand.')
    print(f'# Scans from {len(by_year)} years; {len(set(accepted))} of {total} candidates accepted.')
    print('\n'.join(sorted(set(accepted))))
    print(f'scan years: {len(by_year)}, candidates: {total}, accepted: {len(set(accepted))}', file=sys.stderr)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
