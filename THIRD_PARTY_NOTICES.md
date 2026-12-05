# Third-party notices

## Harbor

Parts of the poster loading and page pre-loading are ported from Harbor
(<https://github.com/harborstremio/harbor>): the poster colour plate and retry
policy (`lib/shared/widgets/poster_plate.dart`, used by
`lib/shared/widgets/fallback_poster_image.dart`) the idle page pre-load
(`lib/features/manga/presentation/manga_home_prefetch.dart`), and the layout
of the results shown while searching
(`lib/features/search/presentation/widgets/search_instant_results.dart`).

```
MIT License

Copyright (c) 2026 Harbor

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## CuNNy

AnimeWitcher includes selected CuNNy mpv user shaders and their embedded model
coefficients (© 2024 funnyplanter, **LGPL-3.0-or-later**). Metal weight assets
are repackaged derivatives under the same license. See [provenance, rebuild
instructions and distribution checklist](third_party/cunny/README.md).
The [notice](assets/cunny/licenses/NOTICE.txt), [LGPL](assets/cunny/licenses/COPYING.LESSER)
and [GPL](assets/cunny/licenses/COPYING) accompany the shader sources.

## Anime4K preview shaders

The on-demand comparison bundles the unmodified
[Anime4K v4.0.1 shader archive](https://github.com/bloc97/Anime4K/releases/tag/v4.0.1)
(© 2019–2021 bloc97, MIT). Its shader files include the copyright and MIT
permission notice. The preview verifies the full archive and extracts only
the existing pinned shader subset in its own cache, independently of the
shader directory chosen for video playback.
