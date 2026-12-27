// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

extension AgentCommand {
  private static func text(_ name: String, _ summary: String, isRequired: Bool = false) -> Option {
    Option(name: name, kind: .text, summary: summary, isRequired: isRequired)
  }

  private static func number(_ name: String, _ summary: String, minimum: Int64? = nil) -> Option {
    Option(name: name, kind: .number, summary: summary, isRequired: false, minimum: minimum)
  }

  private static func flag(_ name: String, _ summary: String) -> Option {
    Option(name: name, kind: .flag, summary: summary, isRequired: false)
  }

  private static func choice(
    _ name: String, _ choices: [String], _ summary: String, isRequired: Bool = false
  ) -> Option {
    Option(name: name, kind: .choice(choices), summary: summary, isRequired: isRequired)
  }

  private static let tab = text("tab", "Tab ID.", isRequired: true)
  private static let tabs = Option(
    name: "tab", kind: .list, summary: "Ids of one or many tabs.", isRequired: true)
  private static let folder = text("folder", "Id or name.", isRequired: true)
  private static let parent = text("parentFolder", "Parent id or name. Empty for the root.")
  private static let namedProfile = text("profile", "Id or name.", isRequired: true)
  private static let name = text("name", "New name.", isRequired: true)
  private static let key = text("key", "Key from settings list.", isRequired: true)
  private static let targetWindow = text("window", "Window id. Defaults to the current window.")
  private static let favorite = text("favorite", "Id or title.", isRequired: true)
  private static let space = text("space", "Id or name.", isRequired: true)
  private static let color = text("color", "Such as ocean, rose or #4A90D9.")
  private static let symbol = text("symbol", "An SF Symbol or an emoji.")
  private static let index = number("index", "The new place in the list, from 0. Usually the end.")
  private static let window = text("window", "Id of the window.", isRequired: true)
  private static let element = text("ref", "From a snapshot: e14.", isRequired: true)
  private static let anElement = text("ref", "From a snapshot: e14.")
  private static let profile = text("profile", "Id or name.")
  private static let timeout = number("timeout", "In milliseconds.")
  private static let outlineOptions = [
    flag("interactive", "Controls only."), text("selector", "First CSS match."),
    number("maxDepth", "Outline depth from 0.", minimum: 0),
    flag("viewportOnly", "Visible elements only."),
    number("maxTokens", "Outline or diff budget in UTF-8 bytes.", minimum: 1),
  ]

  private static let after = number(
    "after", "Only what follows the \"next\" of an answer. Console and network count together.")

  public static let workspace: [AgentCommand] = [
    .init(
      .profiles, "folder move", "Move a folder and its contents within a profile.",
      [
        folder, parent, text("space", "Destination space."),
        flag("pinned", "Pin or unpin the tree."),
      ],
      bare: "folder", action: .folderMove),
    .init(
      .profiles, "space rename", "Rename a space.", [space, name], bare: "space",
      action: .spaceRename),
    .init(
      .profiles, "space switch", "Select a space without raising its window.",
      [space, targetWindow], bare: "space", action: .spaceSwitch),
    .init(
      .profiles, "profile create", "Create a profile.", [name], bare: "name", action: .profileCreate
    ),
    .init(
      .profiles, "profile rename", "Rename a profile.", [namedProfile, name], bare: "profile",
      action: .profileRename),
    .init(
      .profiles, "profile switch", "Select a profile in an existing window.",
      [namedProfile, targetWindow], bare: "profile", action: .profileSwitch),
    .init(
      .profiles, "profile open", "Open a background window for a profile.",
      [namedProfile], bare: "profile", action: .profileOpen),
    .init(
      .profiles, "profile delete", "Delete a profile and its data. Optionally reassign its spaces.",
      [namedProfile, text("moveSpacesTo", "Destination profile id or name.")], bare: "profile",
      action: .profileDelete),
    .init(
      .profiles, "settings list", "List global and profile preferences.", [profile],
      onlyReads: true, action: .settingsList),
    .init(
      .profiles, "settings get", "Read a preference.", [key, profile], bare: "key", onlyReads: true,
      action: .settingsGet),
    .init(
      .profiles, "settings set", "Set a preference with a typed value.",
      [
        key, Option(name: "value", kind: .scalar, summary: "New setting value.", isRequired: true),
        profile,
      ],
      bare: "key", action: .settingsSet),
  ]

  static let webTools: [AgentCommand] = [
    .init(.text, "webmcp list", "List page tools.", [tab], onlyReads: true, webMCP: "list"),
    .init(
      .text, "webmcp call", "Run a page tool.",
      [
        tab, text("name", "Tool name.", isRequired: true),
        Option(name: "arguments", kind: .object, summary: "Tool input.", isRequired: false),
      ], bare: "name", webMCP: "call"),
  ]

  public static let commands = all + webTools
  public static let cli = commands + workspace

  public static let all: [AgentCommand] = [
    .init(.status, "status", "Say whether Shaar runs and lets agents in.", onlyReads: true),
    .init(
      .profiles, "profiles", "List the profiles with their favorites, spaces and folders.",
      onlyReads: true),
    .init(
      .windowList, "window list", "List the open windows.", [profile], onlyReads: true),
    .init(
      .windowOpen, "window open", "Open a window behind the one the user works in.",
      [profile, text("url", "The address to open in it.")]),
    .init(
      .windowFocus, "window focus", "Bring a window to the front. Only if the user asked for it.",
      [window], bare: "window"),
    .init(
      .windowClose, "window close", "Close a window and its tabs.", [window], bare: "window"),
    .init(
      .tabList, "tab list", "List the open tabs, those of the user included.",
      [profile, text("window", "Only tabs of this window.")], onlyReads: true),
    .init(
      .tabOpen, "tab open", "Open a tab in the background and give its id.",
      [
        text("url", "The address to open.", isRequired: true), profile,
        text("window", "The window to open it in."), text("space", "The space to open it in."),
        flag("focus", "Also show the tab to the user."),
      ], bare: "url"),
    .init(
      .tabSelect, "tab select", "Show a tab in its window. Commands do not need this.",
      [tab, flag("focus", "Also bring its window to the front.")], bare: "tab"),
    .init(
      .tabMove, "tab move", "Move tabs, keep their order, and pin them or put them into a folder.",
      [
        tabs, text("window", "The window to move them to."),
        text("space", "The space to move them to."),
        text("folder", "Id or name. Empty to take them out of their folder."),
        flag("pinned", "Pin with --pinned or unpin with --pinned=false."),
        index,
      ], bare: "tab"),
    .init(.tabClose, "tab close", "Close tabs.", [tabs], bare: "tab"),
    .init(
      .folderCreate, "folder create", "Make a folder for tabs.",
      [
        text("name", "Its name.", isRequired: true), profile, text("space", "The space it is for."),
        parent, flag("pinned", "Defaults to the parent’s section or unpinned."),
      ], bare: "name"),
    .init(
      .folderRename, "folder rename", "Give a folder another name.",
      [folder, text("name", "The new name.", isRequired: true)], bare: "name"),
    .init(
      .folderDelete, "folder delete", "Delete a folder and keep its tabs.", [folder],
      bare: "folder"),
    .init(
      .favoriteAdd, "favorite add", "Make a tab a favorite of its profile.", [tab], bare: "tab"),
    .init(
      .favoriteRemove, "favorite remove", "Remove a favorite. Its open page stays as a tab.",
      [favorite], bare: "favorite"),
    .init(
      .favoriteMove, "favorite move", "Change the order of favorites.",
      [favorite, index], bare: "favorite"),
    .init(
      .spaceCreate, "space create", "Make a space.",
      [text("name", "Its name.", isRequired: true), profile, color, symbol], bare: "name"),
    .init(
      .spaceChange, "space change", "Change a space, also its profile.",
      [
        space, text("name", "The new name."), profile, color, symbol,
        number("index", "Its new place, from 0."),
      ], bare: "space"),
    .init(
      .spaceDelete, "space delete", "Delete a space and its tabs. Lists what was in it.", [space],
      bare: "space"),

    .init(
      .goto, "goto", "Open an address in a tab.",
      [
        tab, text("url", "The address to open.", isRequired: true), timeout,
        choice(
          "waitUntil", ["load", "domcontentloaded", "none"],
          "Default load. DOM only in Chromium."
        ),
      ], bare: "url"),
    .init(.back, "back", "Go back in a tab.", [tab]),
    .init(.forward, "forward", "Go forward in a tab.", [tab]),
    .init(
      .reload, "reload", "Load a page again.",
      [tab, flag("hard", "Without what is saved on this Mac.")]),

    .init(
      .snapshot, "snapshot",
      "Read an outline with element refs like e14. Scope by ref or selector.",
      [tab, anElement] + outlineOptions + [
        flag(
          "diff",
          "Changes from the last outline in this scope (+ add, - remove, ~ replace), else full.")
      ], onlyReads: true),
    .init(
      .batch, "batch", "Run actions in order in one tab.",
      [
        tab,
        Option(
          name: "actions", kind: .actions,
          summary:
            "Use each tool's options without tab, e.g. {\"action\":\"click\",\"ref\":\"e1\"}.",
          isRequired: true),
        flag("stopOnError", "Defaults to true."), flag("snapshot", "End with an outline."),
        flag("diff", "End with an outline diff."),
      ] + outlineOptions, bare: "actions"),
    .init(.text, "text", "Read the text of a page.", [tab], onlyReads: true),
    .init(
      .screenshot, "screenshot", "Capture a page or element. Large images return a file path.",
      [
        tab, anElement, flag("fullPage", "Also what is not visible."),
        flag("raw", "Keep CSS resolution without the 1568 px limit."),
        number("width", "Fit within this width in pixels, keeping proportions."),
        number("height", "Fit within this height in pixels, keeping proportions."),
        flag("marks", "Label controls with snapshot refs (PNG or JPEG)."),
        flag("grid", "Draw a 10 by 10 grid, A1 to J10 (PNG or JPEG)."),
        choice("format", ["png", "jpeg", "webp"], "Image format. Defaults to png."),
        number("quality", "JPEG or WebP quality from 1 to 100. Defaults to the browser's choice."),
      ],
      onlyReads: true),
    .init(
      .wait, "wait", "Wait on a page.",
      [
        tab, text("text", "Text appears."), text("noText", "Text absent."),
        text("url", "URL contains."), text("selector", "Visible CSS match."),
        text("hidden", "No visible CSS match."), flag("load", "Page loaded."), timeout,
      ], oneOf: ["text", "noText", "url", "selector", "hidden", "load"], onlyReads: true),

    .init(
      .click, "click", "Click an element, or a point of the visible part of the page.",
      [
        tab, anElement, text("point", "From the top left corner, such as 120,300."),
        number("count", "2 for a double click."),
      ], bare: "ref", oneOf: ["ref", "point"]),
    .init(.hover, "hover", "Move the mouse over an element.", [tab, element], bare: "ref"),
    .init(
      .fill, "fill", "Replace what is in a field.",
      [
        tab, element, text("value", "The new content. Empty to clear it.", isRequired: true),
        flag("append", "Add it to what is there."),
      ], bare: "value"),
    .init(
      .type, "type", "Type text key by key, where the focus is or in an element.",
      [tab, anElement, text("text", "What to type.", isRequired: true)], bare: "text"),
    .init(
      .press, "press", "Press a key, such as Enter, Tab, ArrowDown, a or Shift+Tab.",
      [tab, anElement, text("key", "The key, with the keys to hold.", isRequired: true)],
      bare: "key"),
    .init(
      .choose, "choose", "Choose an option of a list by its text or value.",
      [tab, element, text("option", "The option to choose.", isRequired: true)], bare: "option"),
    .init(
      .scroll, "scroll", "Scroll a page, or until an element is visible.",
      [
        tab, anElement, choice("direction", ["up", "down", "left", "right"], "Where to scroll."),
        number("amount", "How far, in points. Usually 600."),
      ], oneOf: ["ref", "direction"]),
    .init(
      .drag, "drag", "Drag between refs or viewport points.",
      [
        tab, anElement, text("point", "Start at x,y in CSS pixels."),
        text("to", "Destination ref or x,y.", isRequired: true),
        number("steps", "Mouse moves (1 to 100, default 10)."),
      ], oneOf: ["ref", "point"]),
    .init(
      .upload, "upload", "Put files of this Mac into a file field.",
      [
        tab, element,
        Option(name: "files", kind: .list, summary: "The full paths.", isRequired: true),
      ], bare: "files"),

    .init(
      .eval, "eval", "Run a script in a page and give its result, also of a promise.",
      [tab, text("script", "One JavaScript expression.", isRequired: true)], bare: "script"),
    .init(
      .console, "console",
      "Give what the page wrote to the console. The first console or network command in a tab "
        + "starts the recording. To see everything from the start, reload the page after it.",
      [
        tab, number("limit", "Only the last ones. Usually 100."), after,
        flag("errors", "Only errors and warnings."), text("contains", "Only lines with this text."),
        number("wait", "Wait so many milliseconds if there is nothing yet."),
      ], onlyReads: true),
    .init(
      .network, "network",
      "Give the requests of the page since the first console or network command in this tab.",
      [
        tab, number("limit", "Only the last ones. Usually 100."),
        after, text("contains", "Only addresses with this part."),
        text("request", "Id of one request, to get its answer."),
      ], onlyReads: true),

    .init(
      .more, "more", "Give the next part of a long answer.",
      [
        text("id", "The id from that answer.", isRequired: true),
        number("from", "Where to go on, from that answer."),
      ], bare: "id", onlyReads: true),

    .init(
      .dialog, "dialog", "Answer an alert, a question or an input of the page.",
      [
        tab, choice("answer", ["accept", "dismiss"], "What to press.", isRequired: true),
        text("text", "What to write into it first."),
      ], bare: "answer"),
    .init(
      .downloads, "downloads", "List downloads with their state and place.",
      [profile, number("limit", "Only the last ones. Usually 20.")], onlyReads: true),
  ]
}
