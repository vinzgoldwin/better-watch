# Cross-platform change map

The approved architecture is **native SwiftUI on Mac and iPad, and native Kotlin/Compose on Android phones and Google TV / Android TV**. Keep the mobile UI close to the Mac, adapting navigation and sizing to portrait, landscape, and compact screens. TV uses approved layout A: sidebar, four-column grid, and remote focus.

Canonical source and Android build/test host: `/home/kevin/Projects/better-watch` on M1 Asahi. Apple build host: `kego@100.99.243.29`, checkout `/Users/kego/Projects/better-watch`. Android source, SDK, signing key, builds, and USB tests stay on Asahi; do not sync `apps/android/` or `apps/tv/` to the Mac.

| Change | Shared implementation | Mac | iPad | Android |
| --- | --- | --- | --- | --- |
| Favorites, lists, progress | [SharedProfile](src/lib/shared-profile.js), `/api/profile` in [server.js](server.js) | [SharedLibrary.swift](apps/mac/Sources/BetterWatch/SharedLibrary.swift), [Store.swift](apps/mac/Sources/BetterWatch/Store.swift) | **Same SharedLibrary.swift source**, [MobileStore.swift](apps/ipad/Sources/MobileStore.swift) | [Library.kt](apps/android/app/src/main/java/local/kego/betterwatch/Library.kt) |
| Navigation, filtering, metadata | `/api/library`, stable movie IDs | [Models.swift](apps/mac/Sources/BetterWatch/Models.swift), [Views.swift](apps/mac/Sources/BetterWatch/Views.swift) | **Same Models.swift source**, [App.swift](apps/ipad/Sources/App.swift) | [Library.kt](apps/android/app/src/main/java/local/kego/betterwatch/Library.kt), [MainActivity.kt](apps/android/app/src/main/java/local/kego/betterwatch/MainActivity.kt) |
| Covers and Quick Look | Thumbnail and `/api/preview` endpoints | Views.swift | App.swift | MainActivity.kt |
| App icon | [Transparent ribbon master](assets/branding/folded-play-ribbon.png), [export script](scripts/build-icons.mjs) | apps/mac/Resources/AppIcon.icns | AppIcon asset catalog | Adaptive launcher icon and foreground |
| Playback | Range streams, [compatibility HLS and subtitles](src/lib/browser-playback.js) | [Playback.swift](apps/mac/Sources/BetterWatch/Playback.swift), mpv | [NativePlayback.swift](apps/ipad/Sources/NativePlayback.swift), AVPlayer | [Playback.kt](apps/android/app/src/main/java/local/kego/betterwatch/Playback.kt), Media3 |
| Availability | [systemd socket](scripts/remote/better-watch.socket), direct Tailscale `http://100.84.91.81:3300` | Direct Tailscale; disconnect never stops server | Tailscale on device | Direct Tailscale |

The iPad [XcodeGen project](apps/ipad/project.yml) directly references the Mac model and sync files. They are not copied or forked. Android shares the server contract rather than Swift source. Existing React companion code remains in `src/`; it is not the mobile app implementation.

## TV implementation

Platform source lives in `apps/mac/`, `apps/ipad/`, `apps/android/`, and `apps/tv/`. Android's Gradle app includes TV's source, resources, unit tests, and device tests through source sets. Keep the shared Android manifest and dependencies in `apps/android/app/`.

Phone and TV ship in **one Android APK**. The TV launcher opens [TvActivity.kt](apps/tv/src/main/java/local/kego/betterwatch/TvActivity.kt); the phone launcher opens MainActivity. Both directly use LibraryModel, `rememberLibraryResults`, and PlaybackSession. The Android column above applies to both, with TV-specific navigation, film details, playback controls, and remote dialogs in TvActivity. No separate server or profile exists for TV.

Shared server or Android playback/sync changes therefore reach TV as well. UI changes must be applied to both native Android interfaces where relevant, rebuilt, and installed. TV has still film details instead of automatic Quick Look previews, avoiding remote-focus-triggered streaming. Its launcher banner uses the same approved icon, packaged by [build-tv-banner.mjs](scripts/build-tv-banner.mjs).

See [TV instructions](apps/tv/README.md) for controls, installation, local native UI tests, and the physical-device suite. Keep the distinction between local Robolectric integration checks and actual decoder/device E2E results explicit.

## Drive sleep and wake

All apps fetch `GET /api/library` during Connect/foreground reconnect. On Fedora this explicitly wakes the HDD before returning the cached library. No client rebuild is needed for this contract. The root idle monitor requests standby after 10 minutes without I/O or server activity. Scanning and changed playback-position reports protect buffered playback; unchanged paused positions and SSE heartbeats do not reset idle. The server stores activity on the internal runtime filesystem. See [installation and physical verification](scripts/remote/README.md#drive-power-verification).

Systemd mounts the library on demand by stable volume UUID and detaches the mount when the device disappears. Connect ensures the mount is active before waking the disk, so reconnecting the HDD does not require restarting the server or rebuilding any app. Failed requests while disconnected do not permanently disable socket activation. A root service re-attaches a USB-C port whose device never enumerates, so swapping the port between the phone and the HDD does not need a manual replug. Unmount before unplugging to preserve pending writes.

## Shared contract

| Behavior | Native app contract |
| --- | --- |
| Search and sorting | Search titles, relative filenames, cast, and categories, ignoring case and accents. Names and folders use natural number order; equal titles use stable movie IDs. Release-date sorts are offered only when the current view has a dated film; missing release dates sort last in either direction. Platform locale collation can differ for punctuation and non-Latin scripts. |
| Filters | Folder boundaries include descendants without matching similarly named siblings. Category selections use case-insensitive OR matching, include Uncategorized, and show options from the current list/folder/search/artist scope. |
| Navigation | Choosing a saved list resets the query and sort. Choosing a folder retains the saved list, search, and sort, and clears subfolder, artist, and categories. Inside a folder, Artists lists that folder's artists, and choosing one or choosing cast in film details keeps the folder and saved list; without a folder, choosing an artist starts a fresh All Films query. Choosing a category in film details keeps the folder and saved list and clears subfolder, artist, and search. The subfolder picker shows one level at a time with film counts and searches folder names at any depth. Below the collection's own folders, a subfolder holding one film folds into its parent, in the picker and in the film details folder link. Artists lists hide artists with a single film until an artist search is entered. Artists show as a grid of square face photos with name and film count, falling back to initials; a chosen artist's photo sits beside the heading (Mac), the clear-artist control (iPad), or the title (Android phone). While an artist's films are shown, an Artists back control returns to Artists with that artist in view, clearing only the artist filter: a heading button and ⌘[ on Mac, a toolbar button and ⌘[ on iPad, the top-left arrow and system Back on Android phone, and an Artists action and Back on TV, where the artist's tile regains focus. |
| Saved lists | Favorite, Watch Later, and Watched are independent boolean fields. Unwatched is the inverse of Watched. Continue Watching requires an unwatched film and a valid saved resume position; completion removes it. Progress does not automatically mark a film Watched. |
| Pick for me | Choose uniformly from unwatched films in the complete current filtered view. Open normal Quick Look or TV details; playback is explicit. Pick again excludes the current ID when alternatives exist. No eligible films disables the action. |
| Resume | Refresh shared progress before playback. Resume at five seconds or later, except within ten seconds of the end. Save during playback and on pause/close; completion saves zero. |
| Player controls | Hide after three seconds, including while paused. Open description/audio/subtitle panels, active timeline scrubbing, and playback errors keep controls available. Play/pause and normal control interactions reveal/reset them. |
| Quick seeking | Seek exactly five seconds without revealing hidden controls or restarting their timer. Mac/iPad/phone keyboard arrows and phone/iPad double taps use this rule. Hidden TV controls use left/right; visible TV arrows navigate controls, with timeline arrows seeking. Loading feedback can appear separately from the controls. |
| Previews | Mac, iPad, and phone start the first of three preview moments once at 40% volume. Selecting a moment explicitly restarts it. Opening full playback releases the preview. |
| Buffering | Read up to ten minutes ahead and keep recent video behind the playhead, so skips and short jumps play from memory. The timeline moves to a seek target immediately, and loading feedback appears only while needed data is missing. Android keeps one minute behind and caps its buffer at half the app's memory limit; AVPlayer decides what iPad keeps behind. |
| Tracks | Prefer English subtitles when available. Allow audio selection and subtitles Off. Track support follows the platform decoder; Mac uses mpv, mobile and TV use the compatibility API. |
| Lifecycle and network | Mobile and TV pause on leaving the app and reconnect on foreground. Progress events refresh Continue Watching and open detail labels; other galleries do not refilter. Profile writes are serialized and remain addressed to their original server. |

Platform-specific behavior remains deliberate: TV uses still details instead of autoplay previews and D-pad focus instead of touch gestures. Mac retains desktop window/fullscreen, volume, and library maintenance tools; mobile devices use system volume and full-screen playback. Mac can keep playing while another desktop app is active. Image-based subtitles require the Mac player. The Mac hides the description button for missing metadata; mobile/TV show a fallback description.

The shared [native library fixture](tests/fixtures/native-library-contract.json) runs through the actual Swift query used by Mac/iPad and the Kotlin query used by phone/TV. It protects search, category/list combinations, folder boundaries, all seven sorts, Continue Watching resume boundaries, and filtered picking. Phone/TV Robolectric tests exercise control hiding, quiet seeking, and focus through their real Compose interfaces. Builds and these checks do not verify physical iPad/Android/TV input, rotation, or decoding.

Code verification on 2026-10-07: the 18-case library fixture passed on both implementations; all 11 Mac and 12 Android unit/integration tests passed. Android app/test APK builds and lint, the unsigned iPad device build, and the shared-profile/mobile-stream Node tests passed. Android/TV devices were disconnected and the iPad was unavailable, so installation and physical-device verification remain pending.

The Continue Watching / Pick for me implementation and platform delivery status are recorded in [native verification](apps/VERIFICATION.md#continue-watching-and-pick-for-me-2026-10-07).

- `GET /api/library`: titles come from filenames ([titles.js](src/lib/titles.js)); t7 performer folders and scene codes supply artists. `.better-watch-metadata.json` at the library root, `{ "movies": { "<movie id>": { "title"?, "artists"?, "categories"?, "folder"? } }, "folders": { "<folder path>": "Display name" } }`, overrides those fields by movie ID (a `folder` below the film's real folder groups it into a virtual subfolder; rescans of a virtual folder scan its nearest real parent), is returned as `folderTitles` for folder labels, and reloads when edited.
- `artistPhotos` in `/api/library` maps artist names to `/artists/<file>.jpg`, read from `.better-watch-cache/artists/index.json`. [artist-photos.py](scripts/artist-photos.py) fills it: for each artist without an entry it tries Babepedia, then IAFD, crops the largest face with OpenCV YuNet to 480 px square, and records misses as `null` (`--retry` searches them again). It resolves through Cloudflare DNS-over-HTTPS because the local ISP blocks those hosts. Run it with the venv at `~/.local/share/better-watch-media/face` (`python3 -m venv` with `opencv-python-headless`, plus `yunet.onnx` from opencv_zoo) after new artists appear.
- Movie IDs fingerprint the file's size and three 64 KB samples ([content-id.js](src/lib/content-id.js)), so moving or renaming a file on the drive keeps its marks, resume position, thumbnails and curated metadata. Byte-identical copies get the fingerprint plus a path suffix. Changing a file's bytes gives it a new ID.
- `GET /api/storage`: `{ free, total }` in bytes for the library drive, read with `statfs` without touching the disk. Apps fetch it with `/api/library` on connect and refresh, and show free space with a usage bar at the bottom of the sidebar.
- `GET /api/profile`: `{ marks, positions, artistMarks }`.
- `GET /api/profile/events`: SSE. Initial/reconnect snapshot: `{ type: "snapshot", marks, positions, artistMarks }`. Delta: `{ type, id, value }`. Heartbeats touch no HDD files.
- `POST /api/profile/marks/:id`: only changed boolean fields (`favorite`, `watchLater`, `watched`), not a stale full profile.
- `POST /api/profile/positions/:id`: `{ seconds, duration }`, finite values, `0 <= seconds <= duration`, positive duration. Completion saves zero. Resume below five seconds or within ten seconds of the end starts from zero.
- `POST /api/profile/import`: `{ data: { marks?, positions?, artistMarks? }, overwrite?: boolean }`. Migration fills missing IDs by default. False tombstones prevent stale imports resurrecting removed marks.
- Artist favorites currently belong to the existing web companion, stored in the same profile. Native apps support artist browsing.
- `GET /api/playback/:id?audio=<stream index>`: `{ duration, audio, direct, hls, audioTracks, subtitles, subtitleNotice }`. Audio selection is a server stream index. Text subtitle URLs return WebVTT.

Server writes are atomic and serialized. Mark patches preserve simultaneous changes to different fields. Last received playback position wins. Offline synchronization is not implemented.

## Shipping a change

1. Edit the canonical checkout. Check every affected native column above when changing user-facing behavior. Update companion React behavior when applicable.
2. Run focused Node/media tests. Build tracked web assets with `npm run build` when changing React.
3. For server code, restart `systemctl --user restart better-watch.service` when no one is playing a film.
4. Build and test Android locally on Asahi using the [Android instructions](apps/android/README.md). For Apple changes only, check the Mac build copy for unrelated changes before syncing affected Swift files. Follow the [Mac](apps/mac/README.md) and [iPad](apps/ipad/README.md) instructions.
5. Run the affected native UI tests, including portrait/landscape and playback. Reinstall changed native binaries. Server updates alone do not change compiled UI.
6. Keep this map and app READMEs current. Keep the map in the Mac build copy so future tasks started there can find all platforms.
