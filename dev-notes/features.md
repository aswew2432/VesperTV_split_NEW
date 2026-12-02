# Features worth knowing (behaviour that is easy to break)

Read before changing guide/Multiview/profiles/palettes/backup-server logic.

## 12. Features worth knowing
- **Group Management search (2026-10-21):** TV/Movies/TV Shows have independent, session-only
  prefix searches (`group_management_screen.dart`). Case-insensitive, narrows on each character;
  whitespace around the query and leading whitespace in group titles are ignored. Keeps provider
  order and includes hidden groups. Search resets list scroll to the top; Clear restores all groups.
  While filtered, Show results / Hide results applies only to matching titles; unfiltered buttons
  retain Show All / Hide All. Search fields use TvTextFieldGate; submit focuses Show results or
  Clear search for no matches. Number-key tab shortcuts are inactive while search has focus, so
  numeric group prefixes can be entered. Existing deferred initial-download behavior is preserved.
- **Search: one result per movie / show + "Choose a source" (2026-11-28, `claude/search-sources`,
  Discord request):** a provider's copies of one title ("4K: X (2026)", "4KDV: X (2026)", "X (2026)")
  are one result in Search's Movies / TV Shows rows (`SearchScreen._buildTitleRow` / `_buildSeriesRow`).
  `services/search_title_groups.dart`: `groupSearchTitles` groups by `searchTitleKey` (`searchTitleParts`
  = `cleanDisplayTitle` + a " - 2026" year, folded by `TitleSearch.key`: case / accents / punctuation)
  and year ("(2026)" / "[2026]" / " - 2026", else the catalog's release year); different years stay
  apart, and so does a copy without a year when the others have different years. Language-tagged
  copies ("EN - X", "FR - X") group too (the row shows the full name). `titleQualityOf` = the tag:
  4K DV > 4K HDR > 4K > HDR > FHD > HD > SD > none (DV / DoVi / Dolby Vision, 4K / UHD / 2160p,
  HDR / HDR10(+), FHD / 1080p / Full HD, HD / 720p, SD / 480p / 576p; HD / SD / DV in capitals only).
  `cleanDisplayTitle` also drops "HD:", "SD:", "1080p:", "H265:", "DOLBY VISION:" prefixes and a
  trailing "Dolby Vision" now (title pages show the same clean title). Card with 2+ copies: clean title
  + year, "N sources", best tag; OK / tap = `showSearchSourceMenu` (`widgets/search_source_menu.dart`,
  `showGlassMenu` + `TvDialogOption`, first row focused): gold tag, playlist name (only when the
  copies span playlists, else "IPTV"), the provider's full name; the copy in `PlaybackService
  .recentlyPlayed` (episodes by `seriesId`) first, then best picture. One copy = the card and OK as
  before. Grouping runs only on the shown results (DB search max 200 per row), cached per result
  list (`_grouped`); Live TV and Media Hub results are never grouped. Tests: search_title_groups_test,
  search_source_menu_test.
- **Timeline guide** (Settings > Theme > Live TV guide = `guideViewMode` 'live'|'timeline'):
  `_TimelineGuide*` in tv_home_screen.dart. Left/Right step 30-minute slots (`moveHorizontal`),
  Up/Down keep the time column (live "now" for a currently-airing block), entering from groups and
  returning from fullscreen restore focus at the current time, long blocks keep a sticky label, rows
  with no EPG show a placeholder, hold-Select opens a favourite/hide menu. "Live" = compact
  now/next list with details below.
- **Select = preview, Select again = fullscreen (1.0.9+246):** on the Timeline guide and the plain
  Live list (remote, touch, mouse alike) `TvHomeScreen._previewOrOpenChannel` plays the channel
  in the corner preview box; pressing the *now-playing* channel again goes fullscreen. Owner's
  request (changing channel meant fullscreen + back). Deliberately **not** a timed double-press
  (would delay every press ~300 ms, remotes misread timing); a quick double press still works
  as two presses. `_previewChannelId/_previewFuture` make a fast second press await the first
  `play()` (black-screen race). The plain list hands the playing row `_currentChannelFocusNode`,
  so focus is re-requested after the swap. Windows: `DesktopMiniPlayer.play()` starts the stream
  in the holder (reuses its `Player`, own completed→reopen), fullscreen = `take()` + push
  `DesktopPlayerScreen(existingPlayer:)` — no restart. History dialog / Continue Watching still
  go straight to fullscreen (`_selectChannel`).
- **Full-screen video behind the guide (1.0.10, Android only):** Settings > Theme, shown when
  the guide is Timeline (`guideFullVideo`, key `vesper_guide_full_video`, off by default).
  `TvHomeScreen._fullVideo` (TV tab, landscape, not Windows — playing or not): the video is one
  `Positioned.fill` layer behind the whole screen and the corner box is left **empty** (never two
  views of the same controller — the filter bar skips its box too). Guide = 3 rows at the bottom
  (SafeArea bottom 4), `_fullVideoScrim` (same wrapper always, only the colour changes, so columns
  never remount), lighter "now" blocks (`translucent`), tabs/groups columns hidden completely at
  depth > their own (`_collapsible` width 0, child laid out at >= 56 px and clipped), description =
  small card pinned top-right (`_buildFullVideoNowCard`, pending-resume channel when idle).
- **Fullscreen side panel (1.0.10, Android):** Left in `PlayerScreen` (live, no bar focused) opens
  `PlayerSidePanel` — Last channels / My Teams (today's games of followed teams) / Live now (live
  games of active leagues). Left no longer exits: **Back only** (PopScope closes the panel first).
  Explicit key dispatch from one Focus (Left/Right tabs, Up/Down rows, OK plays the channel or the
  game's best match). `savedSportsLeagues()` is shared with the Sports tab; one static
  `SportsChannelMatcher` per session.
- **Movies/TV Shows tab stops a background live channel (1.0.10, Android):**
  `_parkLiveChannel` stops it and makes it the pending-resume channel, so the pill + hold-Right
  restart it. Windows not done (its pill only resumes a running session).
- **Player controls:** a primary row plus a secondary row revealed by pressing Down again (a chevron
  hints it exists); every icon button has a text label; top row shows quality (HD/FHD/4K), FPS and
  audio-channel (e.g. 5.1) badges. "Multiview" button opens Multiview with this channel preloaded.
- **Multiview:** 2 stacked screens or 4 (2x2), toggled by the "2 screens / 4 screens" button in
  the top bar (Up from the top row; remembered in `vesper_multiview_quad`). On entry a popup
  explains one-connection-per-screen, with "Don't show this again" (`vesper_multiview_hide_tips`).
  Select = move audio (volume only), hold Select = Full screen / Reload / Change channel / Remove.
  Keeps the screen awake. Channel picker: group list + search + the current programme under each
  channel; Right from a group lands on the first channel (not the search field — Fire OS keyboard).
  **Presets (2026-11-28, owner: "save preset for multiview on all platform - up to 5 presets"):**
  header **Presets** (Android `MultiviewScreen`, computers / iPhone / Apple TV `DesktopMultiviewScreen`,
  same menu: `widgets/multiview_presets_menu.dart` `showMultiviewPresets`). A preset
  (`services/multiview_presets.dart`, `MultiviewPreset`) = channel ids + names (live only), equal screens
  (closed up) or 1 + 3 (the four places, null = empty), the screen with the sound. OK opens one: channels
  already playing keep their player (moved, no reconnect), the others close before the new ones open one at
  a time; ids missing = found by name, else left out ("N of this preset's channels weren't found"). Hold
  (`HoldToActivate`: remote repeats, mouse hold, touch long-press) = Rename… / Replace with these screens /
  Delete. 5 max: Save asks which one to replace. Opening Multiview empty (no channel, no handover) with
  presets shows the menu first. Stored per viewer in `vesper_multiview_presets` (JSON object
  `{"presets": [...]}`), live-sync key, ids remapped by sync (`_SyncPlaylistRemap._json`). Portrait phone:
  first 2 channels, equal screens. Log `MultiviewPresets:`. test/multiview_presets_test.dart.
  **Picture-in-picture (2026-11-30, .r.o.m.a.n. on Discord: "a PiP mode with up to 3 PiP's on the right overlaying
  a full screen"):** third layout after Equal / 1 + 3 (header button cycles them; computers: the Layout menu),
  remembered in `vesper_multiview_pip` (device key, like `vesper_multiview_main`), saved in presets (`pip`, left out
  of the JSON when false so older apps read equal / 1 + 3). Geometry `multiviewSlotRects(pip: [...])` (shared):
  cell 0 = the whole area, the listed small cells (1-3, those with a channel or being picked) on the right edge,
  ~24 % wide, 16:9, bottom first; no empty boxes over the picture, so **Add screen** (header / screen menu,
  `_addPipScreen`) shows the place only while the picker is open. Same 4 places as 1 + 3 (`_bigLayout`): Swap mode,
  Move to the big screen, hold OK = swap / full screen; removing the big one moves the first small one up. The
  D-pad finds small screens by no direction (they sit inside the big one's rect): `_pipKey` (both screens) =
  Right / Down from the big one -> the bottom small one, Up / Down among them, Left -> the big one, Up past the
  top -> header. Paint order: cell 0 first. Android native tiles: SurfaceViews have no order among themselves,
  so a small screen's hole reports `overlay` and `MultiviewTiles.restack` puts its SurfaceView in the media
  overlay layer (`setZOrderMediaOverlay`; the surface is made again: INVISIBLE 32 ms -> VISIBLE, ExoPlayer
  re-attaches on surfaceCreated). A swap restacks the two players that changed role (a short blink). Logs
  `Multiview: layout ...`, `DesktopMultiview: layout ...`, native `tile N over the other tiles`. Tests:
  multiview_layout_test, multiview_presets_test, desktop_multiview_test, desktop_multiview_remote_test.
  **Full-screen bar (2026-11-29):** a screen in full screen, Down = its bar (Pause / Play, skip by the Skip step,
  Audio track, Subtitles, Stream sources, Reload, Exit full screen; `widgets/multiview_bar_button.dart`). Android
  `MultiviewScreen` also arms Live pause & rewind on a live screen (`LiveTimeshift.arm(tile: true)`); computers /
  iPhone / Apple TV (`DesktopMultiviewScreen`) skip files only (mpv has no live copy). Computers / iPhone get full
  screen from the screen's hover bar (button next to Reload): mouse move / tap = the bar, double-click / Esc = back.
- **Settings > General** (`general_settings_screen.dart`): Android-only "Resume last channel at
  startup" (default on, `vesper_resume_last_channel_at_startup`) and "Show the Multiview tip"; on
  every platform a **History** section: "Clear search & channel history" (recent searches + live
  channels in History) and "Clear Movies & TV Shows history" (VOD/episode entries in the recently-
  played file + the active viewer's saved positions/durations). Active viewer only. Home
  for future small switches (candidates: start-on tab, picture fit, audio language, 12/24 h, confirm
  on exit). Channel up/down in the player is deliberately not done yet — owner wants a better
  scheme adapted to this app first.
- **Welcome prompt:** brand-new users (no playlists) get "Hey beautiful Human, Welcome to
  VesperTV" with Add Playlist / Skip for now.
- **Hide individual live channels** (per playlist, `hiddenChannels`), unhide in
  Settings > Playlist Manager > Hidden Channels. Group hiding is separate. Hold Select on a movie/
  TV group offers **Expand catalog** (full-screen poster grid), Favourite, Hide.
- **Movies/TV Shows:** hero + poster rows; hero description fetched after a 400 ms dwell and cached
  in `PlaylistManager` (shared with the detail screens).
- **Backup servers:** connect tries last-working → main → backups (one pass); live stream *open*
  failures retry other servers. Mid-stream drops do not fail over. Sticks to last-working server.
- **Palettes:** duo-tone `primary`/`secondary`; optional `highlight` is wordmark/swatch decoration
  only. `isMinimal` (Platinum) = flat black with translucent-white glass focus;
  `trueBlack` (Dark / Gold) = hand-built scheme; `vivid` (Neon Green, Aqua, Red, Blue)
  keeps the raw accent as `primary` with black text on solid accent fills rather
  than seeding it into a pastel. Red uses vermilion F45145 / crimson C52C42;
  Blue uses royal blue 4C8DFF / cobalt 2563EB. Blue replaces Habs; old `habs`
  and `green_orange` ids resolve to `blue` when read, leaving viewer storage and
  imported backups untouched. Red is separate from the existing Rosé palette.
- **Viewer profiles** (`ViewerProfile`, `ViewerProfileService`): several viewers sharing one
- **Profile cards/photos and copying Main:** see `dev-notes/profile-cards-photos.md` for
  the new create/edit flow, LAN-only avatar upload, storage/backup and copy-key table.
  device's playlists, each with their own favorites/hidden-groups/watch-history. Main's data lives
  under every *existing* unsuffixed storage key, completely unchanged — never add a step that
  rewrites Main's keys on upgrade; a second-or-later viewer's keys get `__vp_<id>` appended by
  `StorageService._vk`/`_vkp` instead (position/duration keys keep the suffix at the very end, not
  after the prefix, so `clearCache()`'s `startsWith` sweep still catches every viewer's). A
  restricted ("kid") viewer uses a *shown-groups allowlist* (`keyShownGroups`), not the blocklist
  every other viewer uses — see `PlaylistSession._loadViewerScopedState`'s doc comment for why a
  new category must default to hidden for them, not visible. Since 2026-11-23 that set is
  `_KidsHiddenGroups` (playlist_session.dart): hidden = not on the allowlist, *whether or not the
  playlist lists the group*. The old "listed groups minus allowed" let a kid's global search find
  movies left in the catalog under a renamed / dropped category, Uncategorized channels, editor
  renames and every group before the list loaded (Discord report; `test/kids_search_test.dart`).
  Allowed = an allowlist title or its editor name; own groups / NUL move titles pass (the manager
  only gives them for a channel from an allowed group). **Adult-named groups (2026-11-24, LOG-GT8TZG):**
  `utils/adult_groups.dart` `isAdultGroupName` (XXX, ADULT, PORN, 18+, +18, any case; the same words
  What's New skips in SQL) = always hidden on a kids profile, even on its allowlist (Show All, an
  allowlist from before, Vesper AI `allow_groups`, the editor name of such a group). A parent had
  pressed Show All and hidden only the TV tab's adult group; the adult movies sat in their own Movies /
  TV Shows groups. Showing one never saves it (`_applyGroupHiddenChange`), the allowed count leaves
  them out, the Groups page shows a padlock + "Always hidden on a Kids profile" (tap = why). Regular
  profiles are unchanged. Media Hub on a kids profile: every source
  is off until turned on for that profile (`ArchiveService.isKidsProfile`: no saved per-profile
  Enabled = off; a source added while it is in use is turned on for it), and the Media Hub's own
  Sources / Servers buttons ask the PIN (`ArchiveScreen._openWithPin`).
  **Which profiles get a Media Hub source (owner, 2026-11-24, `claude/source-profiles`):** people sharing
  a box want their own add-ons / Stremio account. The sources list stays shared (`vesper_archive_sources`);
  each profile's Enabled lives in its `vesper_archive_source_prefs` (per viewer). `widgets/source_profiles.dart`:
  a **Profiles** row (only with 2+ profiles) on Add a source (link field) and Import from Stremio (the
  "For" choice, default = every regular profile + the kids profile in use) and in a source's options (its
  current profiles, `ArchiveService.profilesWith`). The picker: Only this profile / Every profile / one tick per
  profile; ticking a kids profile asks the PIN unless a kids profile is in use. `setSourceProfiles` /
  `_forProfiles` write EVERY profile's Enabled (`StorageService.get/setArchiveSourcePrefsJson(viewerId:)`)
  and set the shared `enabled` to "every regular profile has it", so a profile made later gets only those.
  Prefs are written before a new source is saved (no profile sees it come and go); the kids "added here = on
  here" rule no longer overrides an explicit choice (`putIfAbsent`). An add-on already added by another
  profile is turned on for the chosen profiles (or the one in use) instead of "Already added"
  (`addSourceProfiles`, `AddonImportResult.nowOn`; Stremio's list ticks the ones off for this profile:
  `hasSourceOn`). Media servers / Trakt / Simkl: options > Profiles after connecting. Remove is still for
  everyone. Tests: source_profiles_test, source_profiles_picker_test.
  **Tabs + Minimalist per profile (owner, 2026-11-25, `claude/profile-tabs`):** his wife's profile turned
  Minimalist on, hid Movies / TV Shows and showed the Media Hub, and his profile had it all too: Settings >
  Interface > Tabs (Home, Live TV, Movies, TV Shows, What's New, Sports Trak, Media Hub, Recordings, Multiview)
  and Minimalist (+ its "before" snapshot) were bare device keys. Now `_vk` like the palette;
  `reloadPaletteForViewer` reloads them on a switch. `_migrateViewerTabs` copies the old device value once to
  every existing profile (marker `vesper_viewer_tabs_migrated`), so nobody's tabs change with the update; a
  profile made later starts with every tab. With 2+ profiles Minimalist leaves the device's own settings alone
  (Launch with profiles selector, Open on, Keep groups open): its hidden tabs already send that viewer's start to
  TV (`effectiveStartSection`). Still device-wide: Sports Trak off, Hide the catch-up group.
  test/profile_tabs_test.dart. `CatalogDatabase`'s own `is_favorite`
  column stopped being the favorite source of truth — `PlaylistManager` injects a live callback
  (`isVodFavorite`/`isSeriesFavorite`) instead; only write that column while Main is active.
  `ViewerProfileService.requireUnlock` is the single PIN choke point for *opening Settings at all*
  from a restricted profile; any direct, non-Settings control that can un-hide something (the TV
  live-channel long-press menu's "Unhide") needs its own `requireUnlock` check. A profile switch
  (`switchTo`) stops playback *before* flipping the active viewer id, then calls
  `PlaylistManager.applyActiveViewer`/`PlaybackService.reloadForViewer`; it only shows because
  `main.dart` wraps the home screen in `Consumer<ViewerProfileService>` keyed by the active viewer's
  id, which remounts the home screen from scratch.

- **Add Playlist > "From phone"** (test build +216, uncommitted): the TV shows a QR code; the phone
  fills `assets/pair/pair.html` and the details land in the M3U/Xtream fields (nothing is saved
  until the user presses Add Playlist). `PhonePairingSession` (`lib/services/phone_pairing_service.dart`),
  UI `widgets/phone_pair_panel.dart`. **Wi-Fi path (default):** a one-session `HttpServer` on the
  TV's private IPv4, random port, 8-char token URL `http://<ip>:<port>/p/<token>`; deliver the
  result only *after* the HTTP response is closed (closing the server force-drops the connection —
  the phone showed a failure for a send that worked). **Relay path** (button "Phone not on this
  Wi-Fi?"): QR = `kPairRelayBase/p#<sessionId>.<key>`; the phone AES-GCM-encrypts in WebCrypto
  (needs HTTPS), PUTs ciphertext; the TV polls every 2 s only while that code is shown and decrypts
  with `cryptography`. Relay server = `tools/pair_relay/` (stdlib Python, memory-only, no logs), live at
  `https://pair.vespertv.app` since 2026-10-13 (own nginx block + cert; see that folder's README).
  An HTTPS page can't call the TV's plain-HTTP LAN address (mixed content), so the two paths need
  two codes — no automatic fallback. The panel hides the Status pane and the resume pill.
- **Resume pill switch:** Settings > General > "Show the 'Hold > to resume' reminder"
  (`vesper_show_resume_pill`, device-wide, default on) → `LiveResumeHint.pillEnabled`; screens hide
  it temporarily with `LiveResumeHint.hideWhileMounted()` (Sports, the phone-pairing panel). Both
  pills check `LiveResumeHint.pillAllowed`. Hold-Right still resumes when hidden.
- **Languages (English + French 1.0.4+227; Spanish + Italian added 2026-10-14, +236, unreleased):** es.dart/it.dart mirror fr.dart's 588 keys (check with a key/placeholder diff); `{s}` plural strings are rephrased in es/it (canal/canales, giorno/giorni don't take an 's'); `trSports` has per-language words/ordinals (`_sportsLanguages`); `trPlural` treats 0 as singular only in French. `lib/l10n/l10n.dart` — English text in
  the code is the key: `tr('Settings')`, placeholders `tr('Season {season}', {'season': n})`,
  `trPlural(n, one, other)` (French treats 0 as singular), `trSports()` pattern-translates ESPN's
  English statuses/standing lines ("Final/OT" → "Fin/Prol.", "Top 5th" → "Haut 5e").
  `lib/l10n/fr.dart` (`kFr`) holds the French; a missing key falls back to English. Not gen-l10n
  on purpose: many strings live in services/dialogs without a BuildContext. Setting: Settings >
  General > Language (Automatic / English / Français), device-wide key `vesper_language`, applied in
  `main()` before `runApp` (splash is translated too). Changing it pops to home, and main.dart keys
  home on `viewerId|L10n.code` so the whole UI remounts. `Intl.defaultLocale` follows it (dates via
  `DateFormat.MMMEd()`/`jm()` are locale-aware; French gets 24 h). `flutter_localizations` (needed
  `intl` ^0.20) translates Flutter's own widgets. **Rules:** wrap every new user-visible string in
  `tr()` and add its French to `fr.dart` (same placeholders); never `tr()` a string that is also an
  id in logic (tab ids 'TV'/'Movies'/…, group 'All'/'Favorites', standings column labels, palette
  labels) — translate those at the display site (`Text(tr(tab))`). Québec French, short forms on
  narrow TV labels (MAJ, PJ/V/D/DP, NIP). Data from providers/ESPN (channel, team, league names)
  stays as-is.
- **European Portuguese (2026-11-26):** `lib/l10n/pt.dart` (`kPt`) by Ricardo Simões (GitHub PR #19, Portugal; 
  informal "tu", Portugal's terms: ecrã, ligação, fornecedor, comando, Fontes, Diferido), started from es.dart on 11-24; the 76
  strings added after that were filled in by Claude in his style (marked block at the end of the file, for his review).
  Wired like Ukrainian: `l10n.dart` (import, `Locale('pt')`, `_dictionaries`, `_ptOrdinal` `2.º`, Sports words), Settings +
  Vesper AI language pickers (`Português (Portugal)`), `VoiceInput.language` `pt-PT`. A Brazilian device (`pt`) gets it too.
  test/l10n_portuguese_test.dart (coverage vs French, placeholders, UI + scores).
- **Polish (2026-11-12, unreleased):** `lib/l10n/pl.dart` (`kPl`, machine-authored, not native-reviewed) mirrors the 2,466 keys of the other
  dictionaries; `test/l10n_polish_test.dart` checks key coverage, placeholders and plurals. Wired in `l10n.dart` (locale, `_dictionaries`,
  `_plOrdinal`, `_sportsLanguages['pl']`), the General-settings picker (`settings_catalog.dart` `languages`), the Vesper AI `language` setting
  and `VoiceInput.language` (`pl-PL`). **Plurals:** Polish has three forms (1 / 2-4 / 5+), so `trPlural` looks up `"$other#few"` in `kPl` for
  2-4 (22-24 ... but not 12-14); the plain `other` key is the 5+ form. Most count strings are written as `"Groups: {n}"` to dodge declension, and
  the English `{s}` plural marker is dropped (the Polish test ignores `{s}` after a letter). **Not Polish:** the built-in voice commands
  (`vesper_commands.dart` understands EN/FR/ES/IT/DE/EL only, so the example commands stay English in the texts) and the Media Hub stream-language
  list (`stream_languages.dart`, `archive_playback_settings.dart`). README / site still say six languages: update them when it ships.
- **Phone mode (1.0.6+232, 2026-10-14):** one APK for everything — no separate phone build
  (same `applicationId`, one updater asset, one Downloader code). `TvHomeScreen` adapts:
  portrait + width < 600 (`_compact`) shows one column at a time via an `IndexedStack`
  (`_phonePage` 0 tabs / 1 groups / 2 content, keeps scroll positions), a "← title" header, Back
  walks 2→1→0 then asks to exit; tab tap → groups, group tap → content; starts (and lands after
  rotating to portrait) on the content page. Live region in portrait = 16:9 video on top, list or
  Timeline below. Landscape phone = the TV layout; on touch/mouse (`!isTelevision`) picking a group
  moves focus into the content so the tabs/groups collapse, and tapping a collapsed strip expands
  it (`_collapsible`, wrappers always present so the column never remounts). Layout "auto" now
  always uses `TvHomeScreen`; only Layout = "Phone" still shows the old `HomeScreen` (to delete).
  Add Playlist stacks its 3 panes in one scroll page when width < 600; My Teams stacks list over
  details; Standings keeps every column and scrolls sideways on touch (TV still drops columns —
  a remote can't scroll sideways). Tested on the owner's Xiaomi (`2509FPN0BC`, 1200x2608 @480dpi,
  adb serial `4ec647bc`). Ideas not done: narrower Timeline channel column in portrait, hide the
  resume pill when the preview already plays that channel, other Sports screens in portrait,
  delete `HomeScreen`.
- **Transfer to another device (1.0.8+240, 2026-10-14):** Settings (last row) > Transfer to another
  device > Send / Receive. No account, no VPS: the sender runs a one-time HTTP server
  (`TransferSendSession`, ports 47821-47825, 10 min, one use) on its LAN IPv4. Code = 9 digits:
  last octet of the sender's IPv4 (3) + a 6-digit secret; the receiver assumes its own first three
  octets. **Two-router homes** (owner: PC on TP-Link 192.168.1.x, Formuler on Helix 10.0.0.x) break
  that assumption → after "Couldn't find the other device" the receiver offers "Type the address
  instead" (keypad gets a dot key; the sender shows "This device: <ip>"). Crypto: receiver sends an
  X25519 public key + HMAC(code); sender checks it (5 wrong → session ends), replies with its key +
  HMAC + AES-GCM payload keyed by HKDF(X25519 shared secret, code). Payload =
  `StorageService.exportForTransfer()` (every SharedPreferences key, type-tagged) minus device-only
  keys (`_transferSkipExact`/`_transferSkipPrefixes`: layout mode, legacy enabled flag, PIN lockout,
  EPG/What's New caches, full-sync timestamps). Receiving: clearCache + EPG + catalog DB wiped,
  `importForTransfer` replaces every transferable key, then `exit(0)` (services hold old state;
  a fresh start is the clean reload). Real-world size: ~0.8 MB for the owner's setup (channel links
  + hidden groups across several playlists). Tested: unit tests (round trip, wrong code, lockout) +
  Formuler → PC send. The **receive UI on a real box and the replace step on a real device are not
  yet tested** — watch for reports.
- **Transfer over the internet (1.0.14+271, 2026-10-16; relay deployed to the VPS 2026-10-16, backup in
  `/root/backup-pair-20261016-084326`, live round trip passed):** Transfer > Send
  is now the internet path (the Wi-Fi one is a "Both devices on the same Wi-Fi?" tile at the
  bottom of that screen — kept so transfers work without our relay) → pick 1 h / 24 h / 7 days → the setup (same export) is gzipped,
  AES-GCM-encrypted and PUT to the relay's **vault** (`tools/pair_relay/relay.py`, `/api/v/<id>`,
  on disk in `/var/lib/pair-relay`, ≤7 days, 8 MB/blob, 2 GB total, pruned every 5 min). Code =
  16 digits → PBKDF2 (60k) → HKDF → blob id + write token (relay keeps its SHA-256) + AES key, so
  the relay can't read it or find its code. Receive takes 9 (Wi-Fi) or 16 (internet) digits and
  picks the path by length; the download works any number of times until expiry. The sender keeps
  `{code, expires}` in `vesper_cloud_transfer` (device-only, excluded from transfers) to show it
  again with Done / Upload again (deletes the old one) / Delete now. `lib/services/cloud_transfer.dart`,
  test `test/cloud_transfer_test.dart` (runs relay.py locally). **Cloud sync later** reuses the
  vault as is: linked devices share a random master secret (`VaultKeys.fromMaster`), re-upload on
  change with a refreshed long TTL (raise `VAULT_MAX_TTL`), envelope `kind` = 'sync'.
- **1.0.15 (+284, 2026-10-16) — favourites per tab, playlist labels, phone touches:**
  - **No Favorites tab any more** (`_tabs` = TV / Movies / TV Shows). Movies/TV Shows group column:
    What's New, **Favourites**, All, groups. Favourites (`_showFavorites`, same lifecycle as
    `_showWhatsNew`) shows starred titles (one row per playlist, "Favourites · name", pseudo-group
    title `__favorites__` so it reuses the row key / first-poster node machinery) then only the
    favourited groups (" · playlist" suffix when mixed). TV's Favourites entry =
    `PlaylistManager.favoriteLiveChannelsWithGroups` (starred + every channel of a favourited live
    group, per playlist). Owner rejected "pin favourited groups to the top of the list" — keep
    favourites behind the one entry.
  - **Playlist labels** with 2+ playlists: Search result cards (`PosterCard.sourceLabel`), TV
    Favourites live list (`_PlaylistDividerRow` inside the first row's item, so row indexes stay),
    Timeline guide (gold tag inside the channel cell, `_playlistTagFor`, never an extra row).
  - **12/24 h clock** (Settings > General, `TimeFormat` in `lib/utils/time_format.dart`, device-wide,
    default 24 h); every time display goes through `TimeFormat.hm/dateTime/dayTime`.
  - **Splash greeting bank** (`lib/utils/splash_greeting.dart`): 15 compliments (owner: positive
    reinforcement, not jokes), cycled one per cold start, index in `vesper_splash_greeting`
    (device-only). Add one = one line + fr/es/it.
  - **Phone:** search icon in the phone header bar; tapping the video in `PlayerScreen` toggles both
    bars on any touch device (`_touch` = `!isTelevision` — `_isTvLayout` is true for a phone held
    sideways, that hid the top bar); hidden top bar ignores taps; **rotate** button in the top bar
    (`_toggleRotation`, forces landscape/portrait without the system lock, released on leaving). Owner
    wants it in the top bar, not floating. Browse posters on Android touch: tap = preview in the hero,
    tap again / double tap = open (`PosterCard.tapToPreview`, Windows already did this).

- **Subtitles & add-ons (1.0.18+309, 2026-10-18; Windows since +336 — `widgets/desktop_subtitles.dart`:
  media_kit tracks + add-on files loaded as data, `Video` draws them, same per-series memory via
  `SubtitleTracks.seriesChoiceFor`):**
  - **Embedded tracks:** the vendored plugin's `SubtitleBridge.java` (see CLAUDE.md §9) lists text
    tracks (PGS/VobSub/DVB image subs skipped) and selects one; cues arrive on an EventChannel and
    `widgets/subtitle_overlay.dart` draws them over `PlayerScreen` (bottom 48, tags stripped). Text
    tracks start **disabled** on every player (Multiview, live). Dart side: `services/subtitle_tracks.dart`
    (`SubtitleTracks`, `languageName`). The player id is the controller's `textureId`
    (`SubtitleTracks.playerIdOf`, the one place with the visible-for-testing ignore).
  - **Online (add-ons):** `services/addon_service.dart` — Stremio protocol, **subtitles resource only**
    (stream add-ons, debrid ones included, go in Media Hub sources instead). Settings > Add-ons (`screens/settings/addons_screen.dart`,
    hidden on Windows) lists the official OpenSubtitles v3 add-on **off** by default; users can add any
    subtitle add-on by manifest link (hold OK = remove). Title → IMDb id via Cinemeta search
    (keyless; Xtream movies `xt_vod_` + episodes `xt_ep_` only; episode = `tt:season:episode` from the
    `S{n}E{n}` name prefix, series name/year from `channel.group`). Downloaded SRT/VTT goes through
    `controller.setClosedCaptionFile` (`SubtitleTracks.useExternal`); the overlay then draws
    `value.caption`. Results sorted app language, English, rest.
  - **Memory:** last 3 online languages (`addOnlineSubtitleLang`) shown in the Subtitles list as
    one-press "Online" entries. A choice made during an episode is saved per series
    (`SubtitleTracks.rememberForSeries`, key `playlistId::group`) and reapplied on every later episode
    by the overlay (`applyForSeries`: same language + label for embedded, first add-on match for
    online); Off forgets it. Movies never auto-apply (owner).
  - Audio: no "audio add-ons" exist (the protocol has catalog/meta/stream/subtitles only); other-language
    audio has to be in the provider's file — the Audio track picker shows it (verified on a
    French/English MobLand file).
- **Player bar (1.0.18):** one row — title left, buttons centred (capped at 60 % width, scale down,
  `VisualDensity.compact`), badges + time right; VOD seek bar above it is 24 px. The old
  chevron-revealed second row is gone (`showMore`/`onToggleMore` now only mean "fullscreen caller").
  Down opens the bar **with Play/Pause focused** (`PlayerScreen._focusBottomBar`, `playFocusNode`).
  Picker sheets (audio, subtitles, online results, Recall) use `TvMenuTile` (ListTile showed a pastel
  focus fill on TV). OK with no bar focused on a live channel toggles the CH+/- info card (4 s,
  45 % black).


## Next episode air date (Codex, unreleased)

The shared series detail header (IPTV and Media Hub, narrow and wide) shows the earliest known
upcoming episode as `Next episode: SxxEyy · date`, or a date alone when numbering is missing.
`NextEpisodeAirDate` is non-focusable; queue order, Play/Resume, watched marks and season controls
are unchanged. A future airing is schedule information, not a promise of a playable stream.

`EpisodeAirDateService` prefers the episode air dates already in `SeriesDetails`. Without a usable
future date, a known TMDB series id can use the user-configured TMDB key and `/tv/{id}`
`next_episode_to_air`; a known IMDb id can use the existing Cinemeta `/meta/series/{id}.json` videos.
No name search, guessing, embedded key, provider URL/credential forwarding or watch-state request.
Missing identities, dates or metadata failures hide the line without blocking playback.

Calendar-only dates include today because their airing time is unknown; ISO timestamps compare
instants and display their local calendar date. Invalid dates/placeholders are dropped. The cache
is bounded to 128 identities, six hours positive / ten minutes empty, reselects the next episode
as time passes, and shares in-flight requests. Late responses cannot replace another show.
EN/FR/ES/IT/EL text; dates follow the selected UI language.

Reference schemas: https://developer.themoviedb.org/reference/tv-series-details and
https://github.com/Stremio/stremio-addon-sdk/blob/master/docs/api/responses/meta.md
Fixtures and widget checks: `test/episode_air_date_test.dart`. Real-device check pending;
IPTV without future metadata needs a known TMDB id plus the existing user TMDB key.


## Media Hub movie resume source (Codex, 2026-10-23; unreleased)

- `archive_playback.dart` records the selected movie stream through
  `ArchiveResumeSource`. Resume with an unfinished saved position reuses that
  choice from the freshly fetched stream list instead of reopening the picker.
- Match the same add-on and exact URL fingerprint first, then a unique full
  name/title fingerprint (allows refreshed signed Debrid/TorBox links). Never
  guess from quality alone or choose a different file silently.
- Resume probes the fresh selection with a one-byte range GET, following redirects
  once and passing the resulting URL to either platform's player. Missing,
  ambiguous or unreachable selection falls back to available choices; an HTTP
  failure is excluded. A sole alternative plays, multiple alternatives use the
  existing picker, none uses the existing no-playable-stream message.
- Store hashes only, never signed URLs, source manifest credentials or file labels.
  Keys contain the same channel id as progress and use the viewer suffix, so Media
  Hub transfer exclusion and viewer deletion also cover them.
- Original selections from older builds were not saved: choose once after this
  change. Play from beginning / completed titles keep normal source selection.
  Movie progress ids and episode/auto-next behavior are unchanged.
- HTTP reachability cannot promise codec support or detect every provider's
  successful-HTTP placeholder clip. Existing player/ArchiveReadyWatch handles
  errors/clips after startup. No real-account/native playback verified here.


## Per-profile theme colours (Codex, 2026-10-24; unreleased)

- `StorageService.getPaletteId`/`setPaletteId` use the viewer suffix. Main keeps
  the original `nox_palette_id` key unchanged; other viewers have independent keys.
- `StorageService.init` snapshots the old shared palette into existing non-Main
  profiles once, preserving explicit profile palettes. The migration marker travels
  with backup/transfer; importing an old backup removes it and migrates next launch.
- New profiles start with the normal default (Platinum), including when copying
  Main's lists/history. A missing viewer palette never falls back to Main's colour.
- `ViewerProfileService.switchTo` invokes its `onViewerChanged` callback after
  saving the active id and reloading playback, before announcing the switch.
  main.dart wires `AppPreferences.reloadPaletteForViewer` to rebuild the app theme.
  Device settings and avatar colours are unchanged; no playlist/network reload.

## Cinemeta catalog visibility (Codex, 2026-10-24; unreleased)

Settings > Media Hub sources > **Show Cinemeta catalog**, on by default. Off
hides the automatic Popular / New / Featured rows attached to stream-only
Cinemeta sources, their genre choices and catalog search results. Custom
catalogs, tracker lists, Favourites and Recently watched remain available;
stream-only add-ons stay enabled to play IMDb titles from catalog/list add-ons.
Cinemeta metadata (posters, movie details, episode lists) remains available.
The setting is shared like Media Hub sources, persists across restarts and
travels with Media Hub data in backup/transfer. Toggling clears current search
and genre filters and applies immediately; enabling refreshes catalog rows.
Regression: `test/archive_cinemeta_catalog_test.dart`. Not built or box-tested.

## Wide cards (2026-11-08, Claude, `claude/wide-cards`)
Settings > Interface > Tabs > **Wide cards** (`AppPreferences.wideCards`, key `vesper_wide_cards`, device
look, off by default; AI settings key `wide_cards`). TV home Movies / TV Shows rows (category, Continue
Watching, watch list, favourites) become 16:9 cards 1.1x taller than posters (`_wideBrowseCards`,
`_browseScale` in tv_home_screen.dart; portrait phones keep posters). `PosterCard.wideStyle`: the
backdrop (`anyBackdropUrl`), else the poster on the left over a 24 px decode of itself (soft blur, no
filter) + dim. Visible cards without one ask `WideArtQueue` (utils/wide_art_queue.dart: after 450 ms on
screen, 2 at a time, newest first, cancelled when scrolled away, a miss never re-asked per session):
movies = `getHeroVodDescription` (get_vod_info, backdrop saved to the catalog DB), shows =
`getHeroSeriesDescription` (most panels already send it in get_series). M3U movies: poster style only.
The Expand catalog grid follows it too (`GroupCatalogScreen._wide`, sizes `PosterCard.wideStyle*`).
Not yet wide: Media Hub rows (fixed stride math + its own focused wide card), Search.

## Data pool overlay (2026-11-29, Claude, `claude/stats-overlay`)
Owner, after davidbenWered's provider sent a 6 Mbit/s episode at 4.5 (LOG-8JJQCQ): "a download speed and data
overlay so users can see how much they are actually downloading. Also the stream data request and what the provider
is giving ... tick some parts of the data pool to keep as an overlay ... 4 corners and ... transparency ... similar to
a RTSS overlay". Settings > Advanced > **Data pool overlay** (folding section): on/off, Overlay corner (4), Overlay
transparency (0 / 25 / 50 / 75 / 100 % of the black background; 100 = text with a shadow), one toggle per line
(`utils/data_overlay_options.dart`: download, need, data, buffer ticked by default; video, audio, dropped, reconnects
(Android only)). Device keys `vesper_data_overlay*`: transfers / backups keep them, sync never (each box its own).
- `services/stream_meter.dart` (`StreamMeter`, pure Dart, tested): Download speed = bytes over the last 5 s; Data used
  = Android's network byte counter since the player opened / mpv's `cache-speed` added up (gaps > 3 s not counted);
  Stream needs = the file's average (movie / episode with size + duration), else **measured** = bits per second of
  stream that arrived (played while playing + what the buffer gained, last minute, 10 s minimum, buffer drops left
  out: works for live MPEG-TS, which declares nothing), else the declared bitrate (HLS BANDWIDTH). mpv: `video-bitrate`
  + `audio-bitrate` (its own packet measure) when there is no file average.
- `StreamReading.slow` (Download speed in amber): the 30 s average under 90 % of Stream needs after 20 s of samples,
  never while a movie / episode rests on a full buffer (StatsBridge `loading` false / mpv `demuxer-cache-idle`; not live: HLS waits between segments), which also
  appends "buffer full". Read-ahead connections show as "· N connections".
- `widgets/data_pool_overlay.dart`: `DataPoolOverlayPanel` (Table of label / value, tabular figures, 12 px on phones,
  14 elsewhere), `AndroidDataPoolOverlay` (StatsBridge `getStats` once a second; new keys `loading`, `bitrate`,
  `codecs`, `audioMime`, `audioCodecs`, `audioChannels`, `audioBitrate`), `DesktopDataPoolOverlay` (only the mpv
  properties the ticked lines need). `DataPoolOverlay.positioned` = an AnimatedPositioned the players place under
  their bars: Android `PlayerScreen._dataOverlayTop/_dataOverlayBottom` (under the touch top bar, under the clock in a
  top-right corner, above the measured bar / options row `_optionsRowKey`), `DesktopPlayerScreen._dataOverlay` (same
  lift as the Data pool card). Not in PiP, Multiview or the guide preview.
Same day, owner: "only have it shown when it's On in the settings. Also add a size % alongside the transparency":
**Overlay size** (75 / 100 / 125 / 150 / 200 %, `vesper_data_overlay_size`, scales text + padding) and a player
**Hide overlay / Show overlay** button shown only while the Settings switch is on (`vesper_data_overlay_shown`, device,
default shown, never synced; `AppPreferences.dataOverlayVisible` = switch && shown && a line ticked): Android options row
tile `data_overlay` (so `opt:data_overlay` for Remote buttons), the phone pill's More (`PlayerControls.onToggleDataOverlay`),
computers' bar button + **O** key, Apple TV options tile, iPhone pill More. The button never changes the Settings switch, so
it doesn't disappear when used.
Tests: test/stream_meter_test.dart (24), player_touch_layout_test (+1). Not box-tested.
