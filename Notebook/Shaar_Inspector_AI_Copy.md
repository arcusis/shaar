# Inspector context, source and page notes

**Copy for AI** (Option-Shift-Command-C) copies the locked element of the [[Shaar_Inspector]] as context for a coding agent. Copy URL uses Shift-Command-C. The context comes from the collectors that the panel already has; there is no second picker and no upload.

## What is copied

Element export puts **one pasteboard item** with plain text, Markdown and PNG. The Markdown includes `Screenshot: <absolute path>`, so a local agent can open the picture when its terminal accepts only text. PNG files are written to `~/Library/Caches/Shaar/Inspector/` with private permissions, and a new capture removes its own files older than seven days. Copy image exports the PNG alone. Copy with notes joins the element and the notes without clearing them.

The message starts with "Attached browser context from" and holds the sanitized page URL, tag, accessible name, role, selector, component and source where known, dimensions, visible text, nearby context, non-default key styles, HTML, ancestry and the DOM path, including same-origin frames. Detailed mode adds bounds, classes, full computed styles, matched CSS with sources, collected console and HTTP errors and technology markers. Copying never starts a page recording by itself.

Names come from ARIA, alt, title or label. Selectors prefer unique IDs, test attributes and stable authored attributes, then short paths, and each one is checked with `querySelectorAll`. HTML keeps the selected tag and its first level of children. Exported Markdown, CSS and DOM data stay in English and as data in every interface language.

## Privacy

Copied URLs lose credentials, query strings and fragments, also inside diagnostics. Text extraction leaves out inputs, text areas, selects, editable content, scripts and templates, and form controls cannot be selected for copying. HTML is formatted from a bounded tree with an attribute allowlist, never raw `outerHTML`; text is limited to about 300 characters and HTML to 2 KiB.

Element pictures hide form controls behind opaque masks, also frames, plugin surfaces and custom-element hosts. If a mask is lost or a control appears, the picture is refused, and a failed or refused copy leaves the clipboard unchanged. In a private window no file is written: the picture travels on the pasteboard only and the Markdown names no path (`InspectorAICopyModel.cachedScreenshot` decides this). The page script runs in the page's world, so the export is developer context, not a security audit.

## Notes

Notes belong to the tab's Inspector model and stay in memory across navigation and closing the panel, until the tab closes. Each has the element's context, an intent (Change, Question or Important) and text. They are never written to preferences or sent anywhere. **Copy all for AI** writes numbered sections grouped by page, then clears the notes and offers **Undo clear**. There are at most 50.

## Source and agent context

The copy menu also offers **Open source** and **Copy for agent**. Open source reads development metadata of React, Vue, Svelte or Angular, or source attributes of locator plugins. For plain DOM it searches the page's own script source maps for one unique element ID. Ambiguous or missing data shows the location as unavailable. The editor can be VS Code, Cursor, Zed or JetBrains, or **Show location**.

The path comes from the page, so a page could otherwise choose which local file opens. Open source therefore opens only files inside a project folder that the user confirmed (`InspectorWorkspaceRoots`). The first path outside every confirmed folder asks for the project folder, which must contain the file and may be neither `/` nor the home folder. Symlinks and `..` are resolved before the check. Declining only shows the location, and **Show location** never asks.

**Copy for agent** copies at most 4 KiB of Markdown: sanitized URL, component chain and source, Playwright locator, role and name, dimensions, key styles and a short HTML excerpt. It takes no picture and collects no diagnostics.

## Verification

`InspectorAIFormatterTests` holds snapshots of the formats and checks the limits and sanitization. Native tests cover tab ownership, copy, clear and undo, clipboard representations and cache cleanup, and `InspectorSourceActionsTests` the source actions. The renderer contracts run the exact page script with real framework metadata. `InspectorAICopyProbe`, part of `InspectorProbe`, copies real elements to a pasteboard of its own, decodes the PNG and checks the masks. These show programmatic behavior, not a paste into a real terminal or chat.

Related: [[Shaar_Inspector_CSS]], [[Shaar_Inspector_Details]], [[Shaar_Inspector_Page_Tools]], [[Engine_Interop_Boundary]], [[Keyboard_Commands]].
