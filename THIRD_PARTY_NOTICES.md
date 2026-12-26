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

## Anime4K preview shaders

The on-demand comparison bundles the unmodified
[Anime4K v4.0.1 shader archive](https://github.com/bloc97/Anime4K/releases/tag/v4.0.1)
(© 2019–2021 bloc97, MIT). Its shader files include the copyright and
[MIT permission notice](assets/anime4k-preview/Anime4K-LICENSE.txt).
The preview verifies the full archive and extracts only
the existing pinned shader subset in its own cache, independently of the
shader directory chosen for video playback.

## background_downloader

The application includes background_downloader 9.8.1 by BBFlight LLC.
The [upstream license and included third-party notices](packages/background_downloader/LICENSE)
and [source provenance](packages/background_downloader/UPSTREAM.md) are preserved.

## Gopeed

The download engine embeds `libgopeed` built from
[GopeedLab/gopeed](https://github.com/GopeedLab/gopeed) v2.0.0
(pinned commit `663a74bf`, full SHA `663a74bfa0395396935bd264b2a0d6861c49db2f`,
tracked in `native/gopeed/PIN`). Native bridge files adapted from Gopeed
(`ios/Runner/GopeedContinuedProcessingManager.swift`,
`ios/Runner/GopeedTaskEventForwarder.{h,m}`) retain their upstream attribution.

Gopeed is licensed under the **GNU General Public License v3.0 (GPLv3)**
(<https://www.gnu.org/licenses/gpl-3.0.html>). Source code for the pinned
version is available at
<https://github.com/GopeedLab/gopeed/tree/663a74bfa0395396935bd264b2a0d6861c49db2f>.
