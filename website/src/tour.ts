// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

interface TabGroup {
  root: HTMLElement;
  select: (id: string, focusTab?: boolean) => boolean;
}

function setupTabGroup(
  root: HTMLElement,
  tabSelector: string,
  panelSelector: string,
): TabGroup | null {
  const tablist = root.querySelector<HTMLElement>('[role="tablist"]');
  const tabs = [...root.querySelectorAll<HTMLButtonElement>(tabSelector)];
  const panels = [...root.querySelectorAll<HTMLElement>(panelSelector)];
  if (!tablist || !tabs.length || !panels.length) return null;

  const nextButton = root.querySelector<HTMLButtonElement>(".tour-next");
  let selected = tabs.findIndex((tab) => tab.getAttribute("aria-selected") === "true");
  const revealSelection = () => {
    const horizontal = window.getComputedStyle(tablist).flexDirection.startsWith("row");
    tablist.setAttribute("aria-orientation", horizontal ? "horizontal" : "vertical");
    const rail = tablist.parentElement;
    if (nextButton && rail) {
      nextButton.hidden = !horizontal || tablist.scrollWidth <= rail.clientWidth + 1;
    }
    const tab = tabs[selected];
    if (!horizontal || !tab) return;
    const end = tab.offsetLeft + tab.offsetWidth;
    if (tab.offsetLeft < tablist.scrollLeft) tablist.scrollLeft = tab.offsetLeft;
    else if (end > tablist.scrollLeft + tablist.clientWidth)
      tablist.scrollLeft = end - tablist.clientWidth;
  };

  const select = (id: string, focusTab = false): boolean => {
    const index = tabs.findIndex((tab) => tab.getAttribute("aria-controls") === id);
    if (index < 0 || !panels.some((panel) => panel.id === id)) return false;
    selected = index;
    for (const tab of tabs) {
      const active = tab === tabs[index];
      tab.setAttribute("aria-selected", String(active));
      tab.tabIndex = active ? 0 : -1;
    }
    for (const panel of panels) panel.hidden = panel.id !== id;
    revealSelection();
    if (focusTab) {
      // A partially visible tab may be covered by the sticky header.
      tabs[index].focus({ preventScroll: true });
      tabs[index].scrollIntoView?.({ block: "nearest", inline: "nearest", behavior: "instant" });
    }
    return true;
  };

  if (typeof ResizeObserver === "function") {
    new ResizeObserver(revealSelection).observe(tablist);
  } else {
    window.addEventListener?.("resize", revealSelection);
  }
  nextButton?.addEventListener("click", () => {
    const id = tabs[(selected + 1) % tabs.length].getAttribute("aria-controls");
    if (id) select(id, true);
  });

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

  select(tabs[selected]?.getAttribute("aria-controls") ?? panels[0].id);

  return { root, select };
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

  const syncFromHash = (scrollMode: false | "instant" | "smooth") => {
    const hash = window.location?.hash?.replace(/^#/, "") ?? "";
    if (!hash) return;
    for (const group of groups) {
      if (group.select(hash, false)) {
        if (scrollMode && typeof group.root.scrollIntoView === "function") {
          const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false;
          const behavior = scrollMode === "instant" ? "instant" : reduced ? "auto" : "smooth";
          group.root.scrollIntoView({ behavior, block: "start" });
        }
        return;
      }
    }
  };

  syncFromHash("instant");
  window.addEventListener?.("hashchange", () => syncFromHash("smooth"));
  document.addEventListener?.("click", (event) => {
    const link = (event.target as Element | null)?.closest<HTMLAnchorElement>('a[href*="#"]');
    if (!link) return;
    const target = new URL(link.href, window.location.href);
    const current = new URL(window.location.href);
    if (
      target.pathname === current.pathname &&
      target.search === current.search &&
      target.hash &&
      target.hash === current.hash
    ) {
      syncFromHash(false);
    }
  });
}
