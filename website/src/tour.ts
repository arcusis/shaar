// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

interface TabGroup {
  root: HTMLElement;
  tabs: HTMLButtonElement[];
  panels: HTMLElement[];
  select: (id: string, focusTab?: boolean) => boolean;
}

function setupTabGroup(
  root: HTMLElement,
  tabSelector: string,
  panelSelector: string,
): TabGroup | null {
  const tabs = [...root.querySelectorAll<HTMLButtonElement>(tabSelector)];
  const panels = [...root.querySelectorAll<HTMLElement>(panelSelector)];
  if (!tabs.length || !panels.length) return null;

  const panelIds = new Set(panels.map((panel) => panel.id));

  const select = (id: string, focusTab = false): boolean => {
    if (!panelIds.has(id)) return false;
    for (const tab of tabs) {
      const active = tab.getAttribute("aria-controls") === id;
      tab.setAttribute("aria-selected", active ? "true" : "false");
      tab.tabIndex = active ? 0 : -1;
      if (active && focusTab) tab.focus();
    }
    for (const panel of panels) {
      panel.hidden = panel.id !== id;
    }
    return true;
  };

  for (const [index, tab] of tabs.entries()) {
    tab.addEventListener("click", () => {
      const targetId = tab.getAttribute("aria-controls");
      if (targetId) select(targetId, false);
    });
    tab.addEventListener("keydown", (event) => {
      let nextIndex = -1;
      if (event.key === "ArrowRight" || event.key === "ArrowDown") {
        nextIndex = (index + 1) % tabs.length;
      } else if (event.key === "ArrowLeft" || event.key === "ArrowUp") {
        nextIndex = (index - 1 + tabs.length) % tabs.length;
      } else if (event.key === "Home") {
        nextIndex = 0;
      } else if (event.key === "End") {
        nextIndex = tabs.length - 1;
      }
      if (nextIndex === -1) return;
      event.preventDefault();
      const targetId = tabs[nextIndex]?.getAttribute("aria-controls");
      if (targetId) select(targetId, true);
    });
  }

  const initialId =
    tabs
      .find((tab) => tab.getAttribute("aria-selected") === "true")
      ?.getAttribute("aria-controls") ?? panels[0].id;
  select(initialId, false);

  return { root, tabs, panels, select };
}

export function initializeTour(): void {
  const groups: TabGroup[] = [];

  const workbench = document.querySelector<HTMLElement>("[data-workbench]");
  if (workbench) {
    const group = setupTabGroup(workbench, "[data-workbench-tab]", "[data-workbench-panel]");
    if (group) groups.push(group);
  }

  const craft = document.querySelector<HTMLElement>("[data-craft-inspector]");
  if (craft) {
    const group = setupTabGroup(craft, "[data-craft-tab]", "[data-craft-panel]");
    if (group) groups.push(group);
  }

  if (!groups.length) return;

  const syncFromHash = (scrollIntoView: boolean) => {
    const hash = window.location?.hash?.replace(/^#/, "") ?? "";
    if (!hash) return;
    for (const group of groups) {
      if (group.select(hash, false)) {
        if (scrollIntoView && typeof group.root.scrollIntoView === "function") {
          const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false;
          group.root.scrollIntoView({ behavior: reduced ? "auto" : "smooth", block: "nearest" });
        }
        return;
      }
    }
  };

  syncFromHash(false);
  window.addEventListener?.("hashchange", () => syncFromHash(true));
}
