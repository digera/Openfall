# Third-party code

| Folder | What | Version | Licence |
|---|---|---|---|
| `runa` | [Runa](https://github.com/BuLEEto/Runa), a pure-Odin text engine. The client shapes and rasterises its text with it (`src/client/ui_draw.odin`). | 1.7.0, commit `4373f3b` | zlib, see `runa/LICENSE`. The tables in `runa/tools/ucd` are Unicode's, under the [Unicode licence](https://www.unicode.org/license.txt). |

`runa` holds the library's packages and the Unicode tables they load, copied
unchanged. Its tests, tools and examples are left out, and so is
`tools/ucd/thai_words.txt`, which only a build with `RUNA_THAI_DICT` reads. To
update it, copy the same folders from a newer release.
