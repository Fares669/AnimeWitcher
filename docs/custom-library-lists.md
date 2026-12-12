# Custom library lists

Open **قوائمي** from the Library while using the native AnimeWitcher catalog. Create a list with a name and optional description, then open it to add native anime or manga. The list count and its first available poster update with the contents. A title can be in several custom lists and in the built-in Library at the same time. To remove an item or a list, confirm the matching name in the dialog; neither action removes a download or changes built-in categories.

## Storage and ownership

Custom lists are saved **on this device only**. They have a versioned settings key scoped to the native catalog and the current AnimeWitcher account, with a separate local guest scope. External catalog shelves are unchanged. The feature does not import data from the original application, call a custom-list cloud endpoint, or sync across devices. A future sync feature needs a verified schema and an explicit migration policy.

Entries keep only the public fields needed to draw and reopen a native title. The canonical native anime/manga URL is the per-list identity, and the same title will not be added twice to one list. The storage format does not retain playback URLs, request headers, or authentication metadata. Edits are serialized within the app and require the currently displayed owner binding. A failed edit or an unreadable stored payload does not replace existing lists with an empty set.

## Validation

The custom-list tests use in-memory storage, fictional titles and injected searches. They do not authenticate, access live services, save media, or modify the built-in library.
