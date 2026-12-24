# Page context actions

Shaar 0.3.1 (#3775) extends Chromium's page context menu with copy and download actions. They work in regular, private and Mini windows.

## Actions

| Click target | Added items |
| --- | --- |
| Selected text | Copy as Plain Text, Copy as Markdown, Copy Quote with Source |
| Link | Copy Clean Link (only when cleaning changes the address), Copy Link as Markdown |
| Image | Download Image |
| Page background (native menu) | Copy URL |

When Chromium's native menu is not available, the same items appear in a Shaar fallback menu together with Open Link in New Tab, Copy Link Address, Open Image in New Tab, Copy Image and Copy Image Address. With the native menu, Chromium supplies its own versions of those. With engine 58 and later the native menu is extended through a page menu protocol, so Shaar's items join Chromium's instead of replacing them. Engine 56, used by 0.3.0, has no such protocol and keeps the fallback.

From ABI minor 33 on, Chromium's menu has View Page Source and View Frame Source again (#4077), for http and https pages. The engine opens the source in a tab in front, also in a private window, and reports it as `view-source:https://…`. Only this menu command can open such a tab: an address that a page, an extension or an agent asks for is refused, and typing it opens nothing. The tab follows the rules for a temporary page in [[Session_Durability]].

Clean links remove `utm_*` and common tracking keys (`fbclid`, `gclid`, `msclkid`, `igsh` and similar), site-specific keys such as YouTube `si` and Amazon `ref`/`pd_rd_*`, and unwrap Google redirect links up to three levels deep (`CleanLink` in BrowserCore). Google sends both `q` and `url`, often with one empty (`/url?sa=t&q=&url=…`), so each is tried until one is a web URL. Command-Shift-C copies the page URL cleaned the same way, in regular, private and Mini windows; Option-Shift-Command-C is Copy for AI (see [[Keyboard_Commands]]).

## How the click is resolved

`PageContextActions` binds one click to the tab, document, profile and window (regular or private) that owned it. Before the menu opens, it runs a bounded script in the page (`PageContextHit.script`) at the click position, normalized to the viewport so Retina scaling and page zoom do not shift it. The reply is untrusted:

- The reply must name the same page URL as the tab, and only web URLs of at most 8,192 bytes are accepted for links and images.
- Selected text counts only when the click lands inside the selection rectangles, and it is capped at 256 KiB. Editable fields, text areas and selects expose no selection commands, and an unrelated selection never leaks into image or link commands.
- A site that opens its own context menu suppresses the Shaar items. A navigation, profile switch or tab change invalidates a pending menu, and the lookup has a short deadline so a slow tab queue cannot change a live menu.
- A click inside a split view first focuses the pane it hit.
- A left press on a page of the other pane selects that pane only when the button is up (#4114). Selecting a tab makes the engine move its view to another window and back. Chromium's `RenderWidgetHostViewCocoa` ends an open press in `viewDidMoveToWindow` with a mouse-up that has no click count, so the page got `mousedown` and `mouseup` but no `click`, and a text selection or drag ended early. `MouseReleaseWait` waits for the mouse-up. A drag or menu that started with the press keeps that event, so it also checks the button itself. That path selects the pane about 0.3 seconds after a drop. A Shaar shortcut in between, such as Command-W or Command-L, selects the pane first, or it would act on the page the user has just left (`BrowserStore.splitPanePress`). The page gets the keyboard back after the move if no other view has it.

## Images

Copy Image and Download Image take pixels from the page's own resource tree (`Page.getResourceContent`), never by fetching the image URL again. Only a raster image from the main frame qualifies. Copy Image writes to the pasteboard only if it has not changed since the click. Download Image writes into the selected profile's download folder and never overwrites: a name that exists gets ` (2)`, ` (3)` and so on. A toast reports success or failure.

## Verification

`PageContextProbe` runs in the hidden verification bundle against a loopback fixture, with a private pasteboard and no visible window. It checks that selected text copies as plain text, Markdown and a quote with the fixture URL; that editable controls and unrelated selections add nothing; that an image link drops tracking parameters; that Copy Image writes one pixel; that Download Image writes into the selected profile's folder; and that switching profiles invalidates the previous menu. `PageContextMenuTests` and `NativePageContextMenuTests` cover the menu composition. These checks use controlled pages and do not cover physical right-clicks on real sites.

Related: [[Shaar_Inspector_AI_Copy]], [[Download_Library]], [[Native_Window_Ownership]], [[Shaar_0.3_Releases]].
