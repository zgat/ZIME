# ZIME third-party notices

ZIME ad-hoc previews ship the locked source inventory, version/signing status,
attribution and license texts in `Contents/Resources/ZIMERelease/`. These are
not Linnet CMS-signed release metadata or an Apple notarization assertion.
The exact upstream pins are also available in `upstreams.lock.json`.

This repository page is a stable, unversioned guide to Linnet's third-party
families. It deliberately does not copy release versions, commits or checksums.
For an installed build, the authoritative inventory is inside the App at:

- `Contents/Resources/LinnetRelease/NOTICE.md` — exact release identities and
  human-readable attribution;
- `Contents/Resources/LinnetRelease/SBOM.spdx.json` — exact SPDX packages,
  licenses and dependency relationships;
- `Contents/Resources/LinnetRelease/VERSION.json` — product identity and the
  SHA-256 binding to that SBOM;
- `Contents/Resources/LinnetRelease/LICENSES/` — shipped third-party license
  texts;
- `Contents/Resources/LICENSE.txt` — Linnet's GNU GPL text, also reused for the
  byte-identical Squirrel GPL text. The updated librime-octagram plugin carries
  its own BSD-3-Clause notice.

## Shipped application and runtime

Linnet is an independent macOS distribution derived from
[Squirrel](https://github.com/rime/squirrel) and powered by
[librime](https://github.com/rime/librime). The shipped runtime also contains:

- [librime-lua](https://github.com/hchunhui/librime-lua), its embedded Lua
  runtime and compatibility code;
- [librime-octagram](https://github.com/lotem/librime-octagram), the shipped
  grammar plugin code;
- [librime-predict](https://github.com/rime/librime-predict);
- LevelDB, marisa-trie, OpenCC, yaml-cpp and Boost static components;
- Darts-clone 0.32 embedded by librime and 0.32h embedded by OpenCC, and
- RapidJSON vendored by OpenCC. The RapidJSON license source URL is not a
  second runtime source owner.

The generated SBOM records both Darts-clone versions separately and
attributes RapidJSON to OpenCC. Exact license expressions and license files belong to the generated
release metadata, not this unversioned guide.

## Shipped language data

ZIME additionally bundles a direct simplified/traditional Chinese-English index
derived from [CC-CEDICT, published by MDBG](https://www.mdbg.net/chinese/dictionary?page=cc-cedict).
This adapted dictionary is separately licensed under
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), not relicensed
under the application's GPL. Its source snapshot, transformation script, and
attribution are `data/zime/cedict.txt.gz`, `scripts/build-zime-lexicon`, and
`resources/ZIME-Lexicon-NOTICE.txt`; the latter is also bundled alongside
`zime-cedict.sqlite3` in the App. This supplement is not yet represented in
Linnet's inherited release-inventory generator.
The region-specific definition strings in `sources/ZIMELocalLexicon.swift`
are also adaptations of that snapshot under CC BY-SA 4.0. They split the
mixed regional note for 你/妳 without replacing its meaning with a summary.
Index revision 2 retains each source headword pair and reading. The display
projection separates explanatory notes from glosses and coalesces duplicate
glosses; full regional definitions remain in the detail surface. These data
adaptations remain under CC BY-SA 4.0 as described in the bundled notice.

Linnet uses selected, pinned inputs from:

- [rime-ice](https://github.com/iDvel/rime-ice) for selected English, radical,
  symbol, emoji/OpenCC and Lua inputs, plus `cn_dicts/ext.dict.yaml` as the one
  Chinese supplement projected into Linnet's Wanxiang-owned dictionary graph;
  rime-ice runtime schemas and its other Chinese dictionaries are not used;
- [HallelujahIM](https://github.com/dongyuwei/hallelujahIM) for Smart English
  frequency, pronunciation and definition inputs;
- [Rime Wanxiang](https://github.com/amzxyz/rime-wanxiang) for the Chinese
  dictionary core and the eight full-/double-pinyin source layouts selected
  from its locked `base` algebra, together with selected migrated poetry and
  specialist dictionary data from the fixed
  [Rime Wanxiang data](https://github.com/amzxyz/rime-wanxiang-data) snapshot
  named under `rime_wanxiang_data` in the lock; and
- [RIME-LMDG](https://github.com/amzxyz/rime-wanxiang-data) for the offline Wanxiang LTS
  grammar model.

The generated release notice identifies the exact locked versions and describes
Linnet's reviewed pronunciation corrections, algebra projection and other
transformations. Wanxiang and RIME-LMDG attribution texts are included in the
App's generated `LICENSES/` directory.

The migrated Wanxiang data dictionaries are licensed under CC BY 4.0, separately
from the application GPL. The original license and its scope statement are
shipped as `LICENSES/Rime-Wanxiang-Data-CC-BY-4.0.txt` and
`LICENSES/Rime-Wanxiang-Data-LICENSE-SCOPE.txt`. That scope does not grant a
general license to the data repository's original program code. ZIME downloads
and redistributes only the explicitly locked dictionary files; repository
tools, program code and third-party binaries are not inputs to this data
projection and are not bundled from that repository. The exact source commit,
tree and per-file digests are recorded in the bundled lock.

A separate compatibility table retains otherwise missing entries from the
explicitly locked older Wanxiang Base name dictionary; it is not a curated or
individually reviewed name list. At build time, ZIME excludes every headword
already supplied by the current Wanxiang dictionaries, preserves the remaining
original tone-coded readings, and caps each static weight at `min(old, 1)`.
This fallback does not restore the old name frequencies or change Rime's
normal learning behavior. Its historical source identity and digest are under
`rime_wanxiang.legacy_name_dictionary` in the bundled lock, and the same
Wanxiang CC BY 4.0 attribution applies.

The App-level GNU GPL version 3 text also supplies the applicable GPL terms for
the selected rime-ice and Hallelujah inputs; their exact locked source-license
bytes are verified when release metadata is generated.

## Development-only input

[rime-octagram-data](https://github.com/lotem/rime-octagram-data) is a locked
grammar regression fixture only. It is distinct from the shipped
`librime-octagram` plugin. Its model and license are not included in the App,
language packs, installer metadata, generated release NOTICE or generated SBOM.
