// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

export function initializeMenu(document: Document): void {
  const buttons = [...document.querySelectorAll<HTMLButtonElement>(".menu-control")];
  if (!buttons.length) return;

  const pairs = buttons
    .map((button) => {
      const targetId = button.getAttribute("aria-controls");
      const navigation =
        (targetId ? document.getElementById(targetId) : null) ??
        button.closest("header, section")?.querySelector<HTMLElement>(".mobile-nav") ??
        document.querySelector<HTMLElement>(".mobile-nav");
      return navigation ? { button, navigation } : null;
    })
    .filter((entry): entry is { button: HTMLButtonElement; navigation: HTMLElement } =>
      Boolean(entry),
    );

  if (!pairs.length) return;

  const closePair = ({
    button,
    navigation,
  }: {
    button: HTMLButtonElement;
    navigation: HTMLElement;
  }) => {
    delete navigation.dataset.open;
    button.setAttribute("aria-expanded", "false");
    button.textContent = "Menu";
  };

  const isInsidePair = (pair: (typeof pairs)[number], target: EventTarget | null): boolean => {
    const node = target as Node | null;
    return Boolean(node && (pair.button.contains(node) || pair.navigation.contains(node)));
  };

  for (const pair of pairs) {
    const { button, navigation } = pair;
    button.hidden = false;
    button.addEventListener("click", () => {
      if (navigation.dataset.open) {
        closePair(pair);
        return;
      }
      for (const other of pairs) {
        if (other !== pair && other.navigation.dataset.open) closePair(other);
      }
      navigation.dataset.open = "true";
      button.setAttribute("aria-expanded", "true");
      button.textContent = "Close";
    });
    for (const element of [button, navigation]) {
      element.addEventListener("focusout", (event) => {
        if (navigation.dataset.open && !isInsidePair(pair, event.relatedTarget)) {
          closePair(pair);
        }
      });
    }
    navigation.addEventListener("click", (event) => {
      const target = event.target as Element | null;
      if (target && typeof target.closest === "function" && target.closest("a")) closePair(pair);
    });
  }

  document.addEventListener("pointerdown", (event) => {
    for (const pair of pairs) {
      if (pair.navigation.dataset.open && !isInsidePair(pair, event.target)) closePair(pair);
    }
  });

  document.defaultView?.addEventListener("resize", () => {
    for (const pair of pairs) {
      if (
        pair.navigation.dataset.open &&
        document.defaultView?.getComputedStyle(pair.button).display === "none"
      ) {
        closePair(pair);
      }
    }
  });

  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    for (const pair of pairs) {
      if (pair.navigation.dataset.open) {
        closePair(pair);
        pair.button.focus();
      }
    }
  });
}
