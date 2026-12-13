# Space icon picker

Spaces and profiles each have an icon. The Space editor, the profile editor and profile onboarding choose it in `SymbolPicker`, a searchable grid shared by all three. The Settings, sidebar, window toolbar, Library overview and profile color surfaces draw it through `SymbolImage`. The stored value is one string on the Space or profile: an SF Symbol name, a custom vector icon identifier, or, for older data, plain text such as an emoji.

## Catalog

`SymbolCatalog` groups symbols into sections: General, Work, Communication, Travel, Food, Nature, Money, Health, Sports, Devices, Media, Education, Home, Faith, Flags and Symbols. Section headers are VoiceOver headings. A symbol appears once across sections, and every entry must resolve to a system symbol or a custom icon. Search matches the section name (English and localized), the symbol name, and keyword aliases such as "plane flight" for an airplane.

The Faith and Flags sections were added in 0.3.0 (#3766). They use custom monochrome vector icons (`CustomSymbolIcon`, identifiers prefixed `shaar.`) drawn on a 24 by 24 grid. They inherit the surrounding foreground style and scale with the font, and `templateNSImage` renders them for native menus.

- Faith: Star of David, synagogue, menorah, Torah scroll, church, cross, Orthodox cross, mosque, star and crescent, peace dove.
- Flags: the Israeli flag, followed by the system flag symbols (crossed flags, checkered flags).

Section names and accessibility labels are localized in English and Hebrew in `Settings.xcstrings`.

## Layout

The popover is 312 by 340 points (#3777). Each icon button is 36 points with 6 points of spacing, so six columns need 246 points. Earlier the popover was 300 points wide. With the 17-point scrollbar that macOS shows for persistent scrollbars, the grid then had 243 points and fell back to five columns. The 312-point width keeps six columns, and `SymbolPickerTests` checks the arithmetic against the real scroller width. The inline variant used by profile onboarding fills its container instead of using the fixed size.

## Verification

`SymbolCatalogTests` covers unique, resolvable entries, section headings, keyword search, readable accessibility labels, Faith and Flags search results, and rendering of every custom icon. `SymbolPickerTests` covers the six-column fit and inline sizing. Hosted visual captures in light and dark mode show the six-column grid with its captions.

Related: [[Profile_Space_Isolation]], [[Sidebar_Tab_Organization]], [[Hebrew_Localization]], [[Shaar_0.3_Releases]].
