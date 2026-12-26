// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Behavior for the interactive Shaar window on the home page (markup in components/demo.ts).

interface TabRef {
  space: number;
  tab: number;
  title: string;
  host: string;
  page: string;
}

function escapeText(value: string): string {
  return value.replace(/[&<>"]/g, (character) => `&#${character.charCodeAt(0)};`);
}

export function initializeDemo(): void {
  const demo = document.querySelector<HTMLElement>("[data-demo]");
  if (!demo) return;
  const spaces = [...demo.querySelectorAll<HTMLElement>(".demo-space")];
  const dots = [...demo.querySelectorAll<HTMLButtonElement>(".demo-dot")];
  const tabButtons = [...demo.querySelectorAll<HTMLButtonElement>(".demo-tab")];
  const images = [...demo.querySelectorAll<HTMLImageElement>(".demo-page-image")];
  const hosts = [...demo.querySelectorAll<HTMLElement>("span[data-host], p[data-host]")];
  const page = demo.querySelector<HTMLElement>(".demo-page");
  const launcher = demo.querySelector<HTMLElement>(".demo-launcher");
  const input = launcher?.querySelector<HTMLInputElement>("input");
  const results = launcher?.querySelector<HTMLElement>(".demo-results");
  const noMatches = launcher?.querySelector<HTMLElement>("[data-no-matches]");
  const popover = demo.querySelector<HTMLElement>(".demo-popover");
  const controlsButton = demo.querySelector<HTMLButtonElement>("[data-controls]");
  const siteStatus = popover?.querySelector<HTMLElement>("[data-site-status]");
  const clearSiteDataButton = popover?.querySelector<HTMLButtonElement>("[data-clear-site-data]");
  if (
    !page ||
    !launcher ||
    !input ||
    !results ||
    !noMatches ||
    !popover ||
    !controlsButton ||
    !siteStatus ||
    !clearSiteDataButton
  )
    return;

  const allTabs: TabRef[] = tabButtons.map((button) => ({
    space: Number(button.dataset.space),
    tab: Number(button.dataset.tab),
    title: button.textContent?.trim() ?? "",
    host: button.dataset.host ?? "",
    page: button.dataset.page ?? "",
  }));
  const selectedTab = new Map<number, number>(spaces.map((_, index) => [index, 0]));
  let currentSpace = 0;
  let highlighted = 0;
  let launcherTrigger: HTMLElement | null = null;
  const switches = [...popover.querySelectorAll<HTMLButtonElement>(".demo-switch")];
  const permissionsByOrigin = new Map<string, Set<string>>();
  const clearedOrigins = new Set<string>();
  let activeOrigin = allTabs[0]?.host ?? "";

  const updateSiteData = () => {
    const cleared = clearedOrigins.has(activeOrigin);
    clearSiteDataButton.textContent = cleared ? "Site Data Cleared" : "Clear Site Data";
    clearSiteDataButton.disabled = cleared;
    siteStatus.textContent = cleared
      ? `Site data cleared for ${activeOrigin} in preview.`
      : "Changes only affect this preview.";
  };

  const show = (space: number, tab: number) => {
    currentSpace = space;
    selectedTab.set(space, tab);
    demo.dataset.color = dots[space]?.dataset.color ?? "green";
    for (const element of spaces) element.hidden = Number(element.dataset.space) !== space;
    for (const dot of dots)
      dot.setAttribute("aria-pressed", String(Number(dot.dataset.space) === space));
    for (const button of tabButtons) {
      button.setAttribute(
        "aria-pressed",
        String(Number(button.dataset.space) === space && Number(button.dataset.tab) === tab),
      );
    }
    for (const image of images)
      image.hidden = !(Number(image.dataset.space) === space && Number(image.dataset.tab) === tab);
    activeOrigin = allTabs.find((item) => item.space === space && item.tab === tab)?.host ?? "";
    for (const element of hosts) element.textContent = activeOrigin;
    for (const toggle of switches) {
      const enabled =
        permissionsByOrigin.get(activeOrigin)?.has(toggle.getAttribute("aria-label") ?? "") ??
        false;
      toggle.setAttribute("aria-pressed", String(enabled));
    }
    updateSiteData();
    page.scrollTop = 0;
  };

  const closeOverlays = () => {
    launcher.hidden = true;
    input.setAttribute("aria-expanded", "false");
    input.removeAttribute("aria-activedescendant");
    popover.hidden = true;
    controlsButton.setAttribute("aria-expanded", "false");
    noMatches.hidden = true;
  };

  const matches = (query: string) => {
    const text = query.trim().toLowerCase();
    return text
      ? allTabs.filter((item) => `${item.title} ${item.host}`.toLowerCase().includes(text))
      : allTabs;
  };

  const renderResults = () => {
    const found = matches(input.value);
    highlighted = Math.min(highlighted, Math.max(0, found.length - 1));
    const rows = found.map(
      (item, index) =>
        `<li id="demo-result-${index}" role="option" aria-selected="${index === highlighted}" data-space="${item.space}" data-tab="${item.tab}"><img src="/assets/screens/fav-${item.page}.png" width="16" height="16" alt=""><span>${escapeText(item.title)}</span><em>${escapeText(item.host)}</em>${index === highlighted ? '<kbd aria-hidden="true">↩</kbd>' : ""}</li>`,
    );
    results.innerHTML = rows.join("");
    noMatches.hidden = !input.value.trim() || found.length > 0;
    const active = results.querySelector<HTMLElement>('[aria-selected="true"]');
    if (active) input.setAttribute("aria-activedescendant", active.id);
    else input.removeAttribute("aria-activedescendant");
    return active;
  };

  const openLauncher = (trigger: HTMLElement) => {
    launcherTrigger = trigger;
    closeOverlays();
    launcher.hidden = false;
    launcher.scrollTop = 0;
    input.setAttribute("aria-expanded", "true");
    input.value = "";
    highlighted = 0;
    renderResults();
    input.focus();
  };

  const dismissLauncher = () => {
    closeOverlays();
    const triggerIsHidden = !launcherTrigger || launcherTrigger.closest("[hidden]") !== null;
    const focusTarget = triggerIsHidden
      ? demo.querySelector<HTMLElement>(".demo-address")
      : launcherTrigger;
    focusTarget?.focus();
  };

  const dismissControls = () => {
    closeOverlays();
    controlsButton.focus();
  };
  launcher.querySelector(".demo-close")?.addEventListener("click", dismissLauncher);
  popover.querySelector(".demo-close")?.addEventListener("click", dismissControls);

  const choose = (row: HTMLElement | null | undefined) => {
    if (!row) return;
    show(Number(row.dataset.space), Number(row.dataset.tab));
    dismissLauncher();
  };

  for (const dot of dots)
    dot.addEventListener("click", () =>
      show(Number(dot.dataset.space), selectedTab.get(Number(dot.dataset.space)) ?? 0),
    );
  for (const button of tabButtons)
    button.addEventListener("click", () =>
      show(Number(button.dataset.space), Number(button.dataset.tab)),
    );
  for (const trigger of demo.querySelectorAll<HTMLElement>("[data-launcher]"))
    trigger.addEventListener("click", () => openLauncher(trigger));

  controlsButton.addEventListener("click", () => {
    const opening = popover.hidden;
    closeOverlays();
    if (!opening) return;
    updateSiteData();
    popover.hidden = false;
    popover.scrollTop = 0;
    controlsButton.setAttribute("aria-expanded", "true");
    switches[0]?.focus();
  });
  popover.addEventListener("keydown", (event) => {
    if (event.key === "Tab" && event.shiftKey && event.target === switches[0]) {
      event.preventDefault();
      dismissControls();
    }
  });
  for (const toggle of switches) {
    toggle.addEventListener("click", () => {
      const permission = toggle.getAttribute("aria-label") ?? "";
      const permissions = permissionsByOrigin.get(activeOrigin) ?? new Set<string>();
      if (toggle.getAttribute("aria-pressed") === "true") permissions.delete(permission);
      else permissions.add(permission);
      permissionsByOrigin.set(activeOrigin, permissions);
      toggle.setAttribute("aria-pressed", String(permissions.has(permission)));
    });
  }
  for (const action of popover.querySelectorAll<HTMLButtonElement>("[data-reload]")) {
    action.addEventListener("click", () => {
      page.classList.remove("is-reloading");
      void page.offsetWidth;
      page.classList.add("is-reloading");
      closeOverlays();
      controlsButton.focus({ preventScroll: true });
    });
  }
  clearSiteDataButton.addEventListener("click", () => {
    clearedOrigins.add(activeOrigin);
    updateSiteData();
    siteStatus.focus();
  });

  input.addEventListener("input", () => {
    highlighted = 0;
    launcher.scrollTop = 0;
    renderResults();
  });
  input.addEventListener("keydown", (event) => {
    if (event.isComposing) return;
    const rows = [...results.querySelectorAll<HTMLElement>("li")];
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      highlighted =
        (highlighted + (event.key === "ArrowDown" ? 1 : rows.length - 1)) %
        Math.max(1, rows.length);
      renderResults()?.scrollIntoView?.({ block: "nearest" });
    } else if (event.key === "Enter") {
      event.preventDefault();
      if (rows.length > 0) choose(rows[highlighted]);
    } else if (event.key === "Tab" && !event.shiftKey) {
      event.preventDefault();
      dismissLauncher();
    }
  });
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || event.isComposing) return;
    if (!launcher.hidden) {
      dismissLauncher();
    } else if (!popover.hidden) {
      dismissControls();
    }
  });
  results.addEventListener("click", (event) => {
    if (event.target instanceof Element) choose(event.target.closest<HTMLElement>("li"));
  });
  // These are non-modal. Moving focus elsewhere must not leave content covered
  // or pull the user back to a trigger they deliberately left.
  document.addEventListener("focusin", (event) => {
    const target = event.target;
    if (!(target instanceof Element)) return;
    if (!launcher.hidden && !launcher.contains(target)) closeOverlays();
    if (!popover.hidden && !popover.contains(target) && !controlsButton.contains(target))
      closeOverlays();
  });
  document.addEventListener("click", (event) => {
    if (
      !(event.target instanceof Element) ||
      event.target.closest(".demo-launcher, .demo-popover, [data-launcher], [data-controls]")
    )
      return;
    closeOverlays();
  });

  // Two-finger horizontal swipe on the sidebar switches Spaces, as in Shaar.
  const sidebar = demo.querySelector<HTMLElement>(".demo-sidebar");
  let swipe = 0;
  sidebar?.addEventListener(
    "wheel",
    (event) => {
      if (Math.abs(event.deltaX) <= Math.abs(event.deltaY)) return;
      event.preventDefault();
      swipe += event.deltaX;
      if (Math.abs(swipe) > 80) {
        const next = (currentSpace + (swipe > 0 ? 1 : spaces.length - 1)) % spaces.length;
        swipe = 0;
        show(next, selectedTab.get(next) ?? 0);
      }
    },
    { passive: false },
  );

  demo.querySelector<HTMLElement>(".demo-hint")?.removeAttribute("hidden");
  sidebar?.removeAttribute("inert");
  demo.querySelector(".demo-toolbar")?.removeAttribute("inert");
  demo.dataset.ready = "true";
}
