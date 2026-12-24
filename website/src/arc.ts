// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { release, repository, type SitePage, streamingNotice } from "./content";
import { legalTable, relatedLinks } from "./legal/shared";
import { commonQuestions, type Question, questionList } from "./questions";

const support = "~/Library/Application Support/Arc";
const exportScript =
  "https://github.com/ivnvxd/arc-export/tree/088a888af3467583ab54e6008abf8e0b40c984db";

/**
 * Everything on this page that is true for one version only. Check it against the app before a new
 * release, change it here, and then set `checkedFor`. A site test compares that with the release.
 */
export const versionLimits = {
  checkedFor: "0.3.5",
  import: [
    `A history with more than 5,000 pages is not imported. The bookmarks still arrive. If the window stays open after <strong>Import Data</strong>, choose <strong>Cancel</strong> and do not import again, or you get the bookmarks twice. This is repaired for the next version (<a href="${repository}/issues/4293">issue 4293</a>).`,
    "Shaar 0.3.5 keeps history for 90 days. Older visits are deleted.",
    "Shaar 0.3.5 cannot export bookmarks yet.",
  ],
  sidebar:
    "Shaar cannot read Arc's sidebar, and it cannot read the list of links that Arc exports.",
};

const features = legalTable(
  ["In Arc", `In Shaar ${release.version}`],
  [
    [
      "Spaces",
      "<strong>Yes.</strong> Each Space has its own tabs, pinned tabs, folders, color and icon.",
    ],
    [
      "Profiles",
      "<strong>Yes.</strong> Each profile has its own sign-ins, history and extensions. Several Spaces can share one.",
    ],
    [
      "Favorites, pinned tabs and folders",
      "<strong>Yes.</strong> Favorites belong to the profile. Pinned tabs and folders belong to the Space.",
    ],
    [
      "Command Bar",
      "<strong>Yes.</strong> Command-T searches your tabs, history, bookmarks and the browser's commands.",
    ],
    ["Split View", "<strong>Yes.</strong> Up to four pages in one window."],
    ["Little Arc", "<strong>Yes.</strong> Links from other apps can open in a small Mini window."],
    [
      "Picture in Picture",
      "<strong>Yes.</strong> A playing video can float when you leave its tab.",
    ],
    ["Extensions", "<strong>Yes.</strong> From the Chrome Web Store. You install them again."],
    [
      "Air Traffic Control",
      "<strong>In part.</strong> A Mini window remembers the Space you chose for a website. You cannot write your own rules.",
    ],
    [
      "Tabs that archive themselves",
      "<strong>In part.</strong> Unused tabs go to sleep and stay in the sidebar. You close them yourself.",
    ],
    [
      "Your own keyboard shortcuts",
      "<strong>No.</strong> Settings shows the shortcuts, but you cannot change them there.",
    ],
    ["Peek, Boosts and Easels", "<strong>No.</strong>"],
    ["Sync and a phone app", "<strong>No.</strong>"],
  ],
);

const bookmarksAndHistory = `<h2 id="bookmarks-and-history">Bring your bookmarks and history</h2>
  <p>Keep Arc installed until you have everything. <a href="https://arc.net/">Its maker says</a> that data on your own Mac stays there, and that the personal data of Arc accounts is deleted within 30 days of December 22, 2026.</p>
  <ol>
    <li>In Shaar, open a Space of the profile that should get the data. Choose <strong>Bookmarks → Bookmarks…</strong>, then <strong>Import… → Arc</strong>.</li>
    <li>Press <code>⇧⌘G</code> and enter <code>${support}/User Data/Default</code>. Choose that folder. Other Arc profiles are beside it, in folders such as <code>Profile 1</code>.</li>
    <li>Shaar shows what it found. Choose <strong>Import Data</strong>. Shaar only reads the files of Arc and does not change them.</li>
  </ol>
  <h3 id="import-limits">Know the limits</h3>
  <ul>${versionLimits.import.map((limit) => `<li>${limit}</li>`).join("")}<li>Arc kept most of what people saved in its sidebar, not in bookmarks. The list of bookmarks can therefore be short or empty.</li></ul>`;

const sidebar = `<h2 id="sidebar">Bring your sidebar</h2>
  <p>${versionLimits.sidebar} There is a way around it for pinned tabs and folders:</p>
  <ol>
    <li>Make a copy of <code>${support}/StorableSidebar.json</code>. This file holds your sidebar.</li>
    <li>Turn it into a bookmarks file with <a href="${exportScript}">arc-export</a>, a free, open-source script. You need Python 3 and Terminal. The script is not ours.</li>
    <li>In Shaar, choose <strong>Import… → Arc</strong> again and select the HTML file.</li>
  </ol>
  <p>Each Arc Space arrives as a folder of bookmarks, with its folders inside. Open a page from there and pin it in the Space where you want it. The script leaves out Favorites and tabs that were not pinned. We tried this with a sample sidebar, not with every version of Arc.</p>`;

const setUpAgain = `<h2 id="set-up-again">What you set up again</h2>
  <ul>
    <li><strong>Spaces and profiles.</strong> You create them again.</li>
    <li><strong>Sign-ins.</strong> Cookies do not move. You sign in to each website once more.</li>
    <li><strong>Passwords.</strong> Shaar does not import passwords and does not offer to save them. Use the extension of a password manager. Passkeys from iCloud Keychain do not work yet.</li>
    <li><strong>Extensions.</strong> Install them again from the Chrome Web Store. An extension that you <a href="/handbook/#extensions-and-passkeys">make global</a> works in every profile, so you sign in to it once.</li>
  </ul>`;

const chooseAnother = `<h2 id="choose-another-browser">Choose another browser if</h2>
  <ul>
    <li>you use Windows, a Mac with an Intel processor, or a macOS before 26;</li>
    <li>you need the same tabs on your phone or on a second computer;</li>
    <li>you want your whole Arc sidebar moved for you;</li>
    <li>you watch protected video every day. ${streamingNotice} Shaar opens some streaming websites in the <a href="/handbook/#protected-video">web engine of macOS</a>, and we cannot promise that every video plays;</li>
    <li>you need a finished browser with promised security updates. Shaar is a beta with known bugs and has <a href="/verification/">no fixed support period</a>.</li>
  </ul>`;

const madeByArc: Question = {
  question: "Is Shaar made by the people who made Arc?",
  answer:
    "No. Shaar is made by Arcusis. It is not affiliated with, sponsored by or endorsed by The Browser Company, the maker of Arc.",
};

export function arcPage(): SitePage {
  return {
    path: "/arc-alternative/",
    title: "Arc alternative for Mac: coming from Arc",
    heading: "Coming from Arc",
    description:
      "What carries over from Arc to Shaar, what does not, how to bring your bookmarks and history, and who should choose another browser.",
    body: `<p>Arc stopped working on Mac and Windows on December 22, 2026. Shaar is a free, open-source browser for Mac with the ideas that many people used Arc for: a sidebar instead of a tab bar, Spaces, and separate profiles. Its design is inspired by Arc.</p>
      <aside class="callout"><h2>Before you start</h2><p>Shaar is a public beta for Macs with Apple silicon and macOS 26 or later. It has no sync, and no version for Windows or phones.</p></aside>
      <p><a class="button" href="/download/">Download for Mac <span aria-hidden="true">↓</span></a></p>
      <h2 id="what-you-find-again">What you will find again</h2>
      ${features}
      ${bookmarksAndHistory}
      ${sidebar}
      ${setUpAgain}
      ${chooseAnother}
      <h2 id="questions">Questions</h2>
      ${questionList([...commonQuestions, madeByArc])}
      ${relatedLinks([
        ["/download/", `Download Shaar ${release.version}`],
        ["/handbook/", "Read the Shaar Handbook"],
        ["/#preview", "Try the sample window"],
        [repository, "See the source on GitHub"],
      ])}`,
  };
}
