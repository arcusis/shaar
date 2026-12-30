// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { arcusisUrl, release, repository, type SitePage, streamingNotice } from "./content";
import { legalTable, relatedLinks } from "./legal/shared";
import { commonQuestions, type Question, questionList } from "./questions";

const support = "~/Library/Application Support/Arc";
const dataFile = `${support}/StorableSidebar.json`;

/**
 * Everything on this page that is true for one version only. Check it against the app before a new
 * release, change it here, and then set `checkedFor`. A site test compares that with the release.
 */
export const versionLimits = {
  checkedFor: "0.3.7",
  import: [
    "Shaar brings up to 100,000 of the newest visits of a profile. The newest come first. A very long history can take 20 minutes or more. You can browse meanwhile, but do not quit Shaar until the import is done.",
    "Shaar keeps history for one year, imported visits too. In <strong>Settings → Privacy &amp; Security</strong> you can choose three months or no limit. Older visits are deleted.",
    "A profile has room for about 5,000 bookmarks, or fewer when their addresses are long. Shaar tells you how many had no room. They stay in Arc.",
    "A profile has room for 12 Favorites. The others become pinned tabs in a folder named Favorites.",
  ],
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

const sidebar = `<h2 id="sidebar">Bring your Spaces, folders and tabs</h2>
  <p>Keep Arc installed until you have everything. <a href="https://arc.net/">Its maker says</a> that data on your own Mac stays there, and that the personal data of Arc accounts is deleted within 30 days of December 22, 2026.</p>
  <ol>
    <li>In Shaar, choose <strong>File → Import from Another Browser…</strong> (or <strong>Bookmarks → Bookmarks…</strong>, then <strong>Import… → Arc</strong>). Shaar reads the sidebar of Arc only then, and changes nothing in Arc.</li>
    <li>Look at what Shaar found. Each Space has a round sign on the gate. Click a sign to see its folders and tabs. <strong>Choose Items</strong> lets you leave out a tab, a folder or a whole Space, take the open tabs too, and choose the profile in Shaar.</li>
    <li>Press <strong>Import</strong>. Nothing is copied before that. <strong>Undo Import</strong> on the next page takes everything out again.</li>
  </ol>
  <p><strong>What comes along:</strong> Spaces with their name, icon and color, folders, pinned tabs with the names you gave them, Favorites, and history from Arc. The pages of a Split View arrive as separate tabs. A tab loads its page when you click it.</p>
  <p><strong>What does not:</strong> archived tabs, Easels, Notes and Boosts.</p>
  <p>Is Arc on another Mac? Bring the file <code>${dataFile}</code> from there, or the list that Arc saves with <strong>Export Data</strong>. If this Mac has no data of Arc, Shaar asks for the file. The list has no icons, colors or profiles.</p>
  <p><strong>On macOS 27, expect one more step.</strong> macOS can keep Shaar out of the data of Arc. Shaar then says so and shows what you can do: choose the folder of Arc, or allow Shaar under <strong>System Settings → Privacy &amp; Security → Files &amp; Folders</strong>.</p>
  <p>We tried this with sample data, not with every version of Arc.</p>`;

const bookmarksAndHistory = `<h2 id="bookmarks-and-history">Bring your bookmarks and history</h2>
  <p>Arc kept most of what people saved in its sidebar, so the list of bookmarks can be short or empty. History now comes along with the main Arc import; to import bookmarks or history from an Arc profile folder separately:</p>
  <ol>
    <li>In Shaar, open a Space of the profile that should get the data. Choose <strong>Bookmarks → Bookmarks…</strong>, then <strong>Import… → Bookmarks and history from Arc…</strong></li>
    <li>Press <code>⇧⌘G</code> and enter <code>${support}/User Data/Default</code>. Choose that folder. Other Arc profiles are beside it, in folders such as <code>Profile 1</code>.</li>
    <li>Shaar shows what it found. Choose <strong>Import Data</strong>.</li>
  </ol>
  <h3 id="import-limits">Know the limits</h3>
  <ul>${versionLimits.import.map((limit) => `<li>${limit}</li>`).join("")}</ul>
  <p>To take your bookmarks out of Shaar again, choose <strong>Bookmarks → Export Bookmarks…</strong>. It is saved in the format that browsers use for bookmarks.</p>`;

const setUpAgain = `<h2 id="set-up-again">What you set up again</h2>
  <ul>
    <li><strong>Sign-ins.</strong> Cookies do not move. You sign in to each website once more.</li>
    <li><strong>Passwords.</strong> Shaar does not import passwords and does not offer to save them. Use the extension of a password manager. Passkeys from iCloud Keychain do not work yet.</li>
    <li><strong>Extensions.</strong> Install them again from the Chrome Web Store. An extension that you <a href="/handbook/#extensions-and-passkeys">use in all profiles</a> has one sign-in for all of them.</li>
  </ul>`;

const chooseAnother = `<h2 id="choose-another-browser">Choose another browser if</h2>
  <ul>
    <li>you use Windows, a Mac with an Intel processor, or a macOS before 26;</li>
    <li>you need the same tabs on your phone or on a second computer;</li>
    <li>you watch protected video every day. ${streamingNotice} Shaar opens some streaming websites in the <a href="/handbook/#protected-video">web engine of macOS</a>, and we cannot promise that every video plays;</li>
    <li>you need a finished browser with promised security updates. Shaar is a beta with known bugs and has <a href="/verification/">no fixed support period</a>.</li>
  </ul>`;

const madeByArc: Question = {
  question: "Is Shaar made by the people who made Arc?",
  answer: `No. Shaar is made by <a href="${arcusisUrl}">Arcusis</a>. It is not affiliated with, sponsored by or endorsed by The Browser Company, the maker of Arc.`,
};

export function arcPage(): SitePage {
  return {
    path: "/arc-alternative/",
    title: "Arc alternative for Mac: coming from Arc",
    heading: "Coming from Arc",
    description:
      "What carries over from Arc to Shaar, what does not, how to bring your Spaces, tabs, bookmarks and history, and who should choose another browser.",
    body: `<p>Arc stopped working on Mac and Windows on December 22, 2026. Shaar is a free, open-source browser for Mac with the ideas that many people used Arc for: a sidebar instead of a tab bar, Spaces, and separate profiles. Its design is inspired by Arc.</p>
      <aside class="callout"><h2>Before you start</h2><p>Shaar is a public beta for Macs with Apple silicon and macOS 26 or later. It has no sync, and no version for Windows or phones.</p></aside>
      <p><a class="button" href="/download/">Download for Mac <span aria-hidden="true">↓</span></a></p>
      <h2 id="what-you-find-again">What you will find again</h2>
      ${features}
      ${sidebar}
      ${bookmarksAndHistory}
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
