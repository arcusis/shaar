# Protected video

Large streaming services refuse a Chromium build without a paid certification, but serve Apple's protection to any WebKit page. Shaar therefore opens their players in WebKit (#4096). The work lands in parts; this note describes what is built.

## Which engine shows an address

`PageEngineRules` in `BrowserCore` decides, and has no side effects.

- `ProtectedVideoSites` lists players by exact host, ignoring a leading `www.`, and by path where a player shares its host with a shop. A service's other hosts stay in Chromium. In particular, other sites sign people in through some of them, and those pages must finish in the engine where they started.
- The user's choice for a site wins over the list. A choice made on a listed player covers every player of that service; any other choice covers one host.
- A submitted form stays where it is, because what it sends cannot move.
- A popup keeps the engine of the page that opened it, so the two pages stay connected.
- A WebKit page stays in WebKit while it navigates itself, so a sign-in that passes through another site returns to the same cookies.

Only the usual port counts as a player. The address's real host decides, never the user name in front of it.

Related: [[Media_Playback]], [[Browser_Architecture]].
