# iOS progressive assembly experiment

Progressive assembly is enabled by default in AnimeWitcher's durable iOS
multipart coordinator for eligible downloads. To turn it off for a comparison
or device-specific regression, add
`--dart-define=ANIMEWITCHER_PROGRESSIVE_IOS_ASSEMBLY=false` to the Flutter build.
Android, desktop, incompatible sources, and the system background downloader
when Dart is suspended are unchanged. This does not write incoming URLSession
bytes into one file.

For a qualified episode (at least 128 MiB, at least four ranges), the
coordinator may copy a **fully downloaded, validated, writer-settled** range
into its offset in disposable staging while another native range is active.
One speculative worker is leased at a time. It neither owns package transfers
nor holds any network admission; normal final assembly has its own budget.
Each early range is capped at 64 MiB. We require known free space for the
remaining staging, all unfinished range files at their full lengths, and the
existing assembly reserve. Any loss of source, file mutation, unknown space,
or worker failure falls back to the existing merge. Copying is not a
background-runtime promise: if iOS suspends Dart, the speculative worker
doesn't run.

Original parts remain the authoritative resume evidence. Early staging is
discardable, has no recovery schema, and is never referenced by a native
download task. Pause and source replacement can discard it; on app-process
loss, restart retains the existing ranges and rebuilds as before. After all
ranges settle, the coordinator requires exact ordered extent coverage,
rechecks source snapshots, and retains the unchanged independent live-file
flush, whole-file SHA-256, durable ready marker, and exclusive final rename.
Until ordinary publication, this can still require up to twice the episode's
logical bytes (final-sized staging plus original parts); it is not a
disk-space saving.

The pre-publication work moved earlier won't necessarily save wall time.
Linux AOT on real temporary files delivered up to 112 of 128 MiB early, but
shorter stage drainage in quiet conditions did not consistently translate to
a faster total under concurrent disk writes. Keep the build-time override
available if real devices regress. A signed iOS device test should validate
locked-screen continuation, memory pressure, and actual mobile write costs;
simulator application launch cannot verify those conditions.
