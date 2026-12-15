# Custom library lists

Open **قوائمي** from the Library while using the native AnimeWitcher catalog. Create a list with a name, optional description, and a chosen cover (one of the 24 official AnimeWitcher presets or an anime poster from the list), then open it to add native anime. Custom lists currently support anime only (`/watch/{id}`). An anime can be in several custom lists and in the built-in Library at the same time. To remove an anime or a list, confirm the action in the dialog; neither action removes a download or changes built-in categories.

## Storage, sync, and ownership

When signed in to an AnimeWitcher account, custom lists synchronize with Firestore using the official AnimeWitcher Android v1.5.1 schema (`users/{profileId}/custom_lists` and `users/{profileId}/custom_lists/{listId}/anime/{animeId}`) and mirror locally for instant startup. Guest sessions remain saved on the device only. External catalog shelves are unchanged.

Entries keep only the public fields needed to draw and reopen a native anime. The canonical native anime URL is the per-list identity, and the same anime will not be added twice to one list. Removing the anime currently used as a list's poster cover automatically resets the cover to the default preset (`style: 0`). Edits are serialized within the app and require the currently displayed owner binding. A failed edit or an unreadable stored payload does not replace existing lists with an empty set.

## Validation

The custom-list tests use in-memory storage, fictional titles, mocked Firestore adapters, and injected searches. They do not authenticate, access live services, save media, or modify the built-in library.
