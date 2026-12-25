// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { appcast, repository, type SitePage } from "../content";
import {
  changeHistory,
  company,
  contactAdvisory,
  legalLinks,
  legalTable,
  mailLink,
  privacyEffective,
  updatedLine,
  websiteHost,
} from "./shared";

const githubPrivacy =
  "https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement";
const applePrivacy = "https://www.apple.com/legal/privacy/";
const cloudflarePrivacy = "https://www.cloudflare.com/privacypolicy/";
const googlePrivacy = "https://policies.google.com/privacy";

const editionTable = legalTable(
  ["", "Website Download Edition", "Mac App Store Edition"],
  [
    [
      "How you obtain it",
      `A disk image or ZIP archive from the Website or from <a href="${repository}/releases">GitHub Releases</a>`,
      "The Mac App Store",
    ],
    [
      "Software updates",
      "Sparkle, an open-source update framework built into this edition (Section 6.2)",
      "Apple, through the Mac App Store. This edition does not contain Sparkle",
    ],
    [
      "Where data is stored",
      "<code>~/Library/Application Support/Arcusis Browser</code>, <code>~/Library/Caches/Arcusis Browser</code>, <code>~/Library/Caches/Shaar</code>, <code>~/Library/Caches/com.arcusis.browser</code>, <code>~/Library/WebKit/com.arcusis.browser</code> and <code>~/Library/Preferences/com.arcusis.browser.plist</code>",
      "The app's sandbox container in <code>~/Library/Containers/</code>",
    ],
    [
      "Crash handler",
      "Chromium's crash handler is included. It writes crash dumps to your Mac only and cannot upload them",
      "Removed",
    ],
    [
      "Control by AI programs",
      "Included, and off until you turn it on (Section 6.10)",
      "Not included",
    ],
  ],
);

const deviceTable = legalTable(
  ["Category", "What it includes"],
  [
    [
      "Browsing data",
      "Per profile: browsing history, cookies, site storage, the HTTP cache, the downloads list, site permissions, site icons, frequently visited sites and the address-bar prediction data the engine derives from your history",
    ],
    [
      "Saved credentials and forms",
      "Passwords, addresses and payment cards you choose to save. The engine encrypts them, and cookies, with a key held in your macOS Keychain under the name “Shaar Safe Storage”",
    ],
    [
      "Workspace",
      "Windows, Spaces, tabs, pinned tabs, folders and Favorites, a backup copy, rolling session backups from the previous 24 hours (used to restore your tabs after an unexpected quit) and the most recently closed window",
    ],
    [
      "Settings and connected accounts",
      "Your settings and, for each Google, Microsoft or Apple account you connect to a profile, the account's name, email address and profile photo",
    ],
    [
      "Extensions",
      "Extensions you install and the data they store. Extensions you make global share one store across all regular profiles",
    ],
    [
      "Developer tools",
      "Screenshots that the Inspector caches, deleted automatically after seven days, and bug-report files you create, which contain a screenshot, console messages and a network log of the page",
    ],
    [
      "Imported data",
      "Bookmarks and history you choose to import from another browser installed on your Mac",
    ],
    [
      "Diagnostics",
      "Local logs, the engine's local statistics file and, in the Website Download Edition, crash dumps. None of these are transmitted",
    ],
  ],
);

const basesTable = legalTable(
  ["Purpose", "Personal data", "Legal basis", "Retention"],
  [
    [
      "Delivering the Website and protecting it against abuse",
      "IP address, request headers and connection metadata, processed by Cloudflare",
      "Our legitimate interest in operating a secure and available website (GDPR Art. 6(1)(f))",
      "We do not keep access logs. Cloudflare's own retention is described in its privacy policy",
    ],
    [
      "Responding to messages and requests you send us, including requests to exercise your rights",
      "Your name, email address, the content of your message and any information you choose to include",
      "Taking steps at your request (Art. 6(1)(b)), our legitimate interest in answering enquiries (Art. 6(1)(f)) and, for rights requests, our legal obligations (Art. 6(1)(c))",
      "For as long as we need to handle the matter, and then for up to three years so that we can show how we handled it, unless a longer period is required by law",
    ],
    [
      "Establishing, exercising or defending legal claims and complying with the law",
      "The data described above, to the extent relevant",
      "Our legitimate interest in protecting our rights (Art. 6(1)(f)) and our legal obligations (Art. 6(1)(c))",
      "For the applicable limitation period or as the law requires",
    ],
  ],
);

function introduction(): string {
  return `${updatedLine(privacyEffective)}
    <p>This Privacy Policy (the “<strong>Policy</strong>”) describes how ${company}, a company incorporated in Israel (“<strong>Arcusis</strong>”, “<strong>we</strong>”, “<strong>us</strong>” or “<strong>our</strong>”), handles personal data in connection with:</p>
    <ol type="a">
      <li>the Shaar web browser for macOS, in each edition that we distribute (“<strong>Shaar</strong>” or the “<strong>Software</strong>”); and</li>
      <li>the website at <a href="/">${websiteHost}</a> and its pages (the “<strong>Website</strong>”),</li>
    </ol>
    <p>together, the “<strong>Services</strong>”. This Policy does not apply to the websites you visit with Shaar, to browser extensions, or to any third-party service that you reach through Shaar. Those are governed by their own terms and privacy policies.</p>
    <aside class="callout"><h2>Summary</h2><p>Shaar has no user accounts, advertising, analytics or telemetry. We do not receive your browsing history, tabs, bookmarks, passwords or other browsing data, and we do not sell or share personal data. What Shaar stores remains on your Mac. Third parties receive data from Shaar only in the situations described in Section 6, chiefly the websites you visit, the search engine you choose, GitHub when the Website Download Edition checks for updates, Google when you use the Chrome Web Store, and Apple when you use Handoff. The Mac App Store Edition carries Apple's “Data Not Collected” privacy label. This summary is provided for convenience. The full Policy below governs.</p></aside>`;
}

function definitionsAndScope(): string {
  return `<h2 id="definitions">1. Definitions</h2>
    <p>In this Policy:</p>
    <ul>
      <li>“<strong>Personal data</strong>” means any information relating to an identified or identifiable natural person, and includes “information” within the meaning of the Israeli Protection of Privacy Law, 5741-1981.</li>
      <li>“<strong>Processing</strong>” means any operation performed on personal data, such as collection, recording, storage, use, disclosure or erasure.</li>
      <li>“<strong>Data Protection Laws</strong>” means all laws that apply to the processing of personal data under this Policy, including the Israeli Protection of Privacy Law, 5741-1981 and the regulations made under it, Regulation (EU) 2016/679 (the “<strong>GDPR</strong>”), the GDPR as retained in the law of the United Kingdom (the “<strong>UK GDPR</strong>”), and the privacy laws of the states of the United States, in each case to the extent applicable.</li>
      <li>“<strong>Website Download Edition</strong>” and “<strong>Mac App Store Edition</strong>” have the meanings given in Section 3.</li>
      <li>“<strong>Third-Party Service</strong>” means a website, extension, search engine, identity provider, platform or other service that is not operated by Arcusis.</li>
    </ul>

    <h2 id="controller">2. Who is responsible for your data</h2>
    <p>${company} is the controller of the personal data we process through the Website and through correspondence with you, as described in Section 7. You can contact us about this Policy or your personal data at ${mailLink()}.</p>
    <p>Data that Shaar stores on your Mac (Section 5) is under your sole control. Arcusis has no access to it and does not process it. When Shaar sends data to a Third-Party Service at your direction (Section 6), that Third-Party Service decides how it is used, under its own privacy policy.</p>

    <h2 id="editions">3. Editions of Shaar</h2>
    <p>We distribute Shaar in two editions: the “<strong>Website Download Edition</strong>”, which you obtain from the Website or from GitHub, and the “<strong>Mac App Store Edition</strong>”, which you obtain from Apple's Mac App Store. Both editions contain the same browser and the same privacy protections. They differ as follows:</p>
    ${editionTable}

    <h2 id="what-we-do-not-collect">4. Information we do not collect</h2>
    <p>Shaar contains no analytics, advertising, attribution or telemetry software, and no crash-reporting service operated by Arcusis or by anyone on our behalf. Arcusis does not receive the pages you visit, your searches, your tabs, your bookmarks, your passwords, your downloads, the contents of your forms, your extensions or information about how you use Shaar. Shaar does not assign you an identifier, and you do not need an account to use it.</p>
    <p>Shaar's browser engine is built from Chromium using the changes published by the ungoogled-chromium project, which remove or disable Google services. As a result, Shaar does not use Chrome Sync, Google sign-in to the browser, Google Safe Browsing, Google's translation service, Chromium usage statistics or crash uploads, or Chromium's component updater. Because Google Safe Browsing is not used, Shaar does not warn you about sites on Google's list of dangerous sites.</p>
    <p>From version 0.3.5, Shaar opens some websites with protected video, and the websites that you choose for it, in WebKit, the web engine that Apple provides with macOS. The changes of the ungoogled-chromium project do not apply to these pages. WebKit has its own warnings about fraudulent websites, which are on. The cookies and site data of these pages are stored on your Mac, separately for each profile. Shaar removes them when you clear the site data of the profile or delete it. You can turn this off for streaming services in Shaar's settings, under Privacy &amp; Security.</p>`;
}

function onYourMac(): string {
  return `<h2 id="on-your-mac">5. Information stored on your Mac</h2>
    <p>Like any web browser, Shaar stores data on your Mac so that it can work. This data is stored in the locations listed in Section 3 and is not transmitted to Arcusis. It is transmitted to a Third-Party Service only as described in Section 6, for example when a website reads a cookie it set earlier.</p>
    ${deviceTable}
    <p>Each profile keeps its own browsing data. Spaces that use the same profile share it. Shaar keeps your browsing history and closed tabs for one year, unless you choose three months or no limit in its settings, and deletes older entries automatically. Bug-report files may contain sensitive information from the page you were viewing. Shaar removes cookie, authorization and token values from the network log unless you choose to include them, but you should review a report before you share it with anyone.</p>
    <h3 id="private-windows">5.1 Private windows</h3>
    <p>A private window uses a temporary profile that is held in memory and erased when the last private window of that profile closes. In private windows, Shaar does not record history, does not save passwords, addresses or payment cards, and does not add the window's tabs to your saved workspace. Websites can save cookies and site data in this temporary profile until then, or, if you choose so in Shaar's settings, only the websites that you allow. Shaar also blocks third-party cookies in private windows, blocks requests to known tracking domains using a bundled copy of the EasyPrivacy list, sends no referrer to other sites, upgrades connections to HTTPS, limits the IP addresses that WebRTC can expose, runs no extensions, denies camera, microphone, location and notification requests, and does not offer its pages to Handoff. Private windows do not make you anonymous. The websites you visit, your employer or school, and your internet service provider can still see your activity.</p>`;
}

const aiPrograms = `<h3 id="ai-control">6.10 AI programs that use Shaar (Website Download Edition)</h3>
    <p>From version 0.3.5, the Website Download Edition can let AI programs on your Mac use the browser. This is off until you turn on “Let AI agents use Shaar” in Shaar's settings, under AI Agents.</p>
    <p>While it is on, every program that runs under your macOS user account can use Shaar, including a program that you have not connected in Shaar's settings. In the windows of all your regular profiles, and with the accounts you are signed in to there, such a program can:</p>
    <ul>
      <li>see your profiles, Spaces, windows, tabs and downloads;</li>
      <li>read the pages in your tabs, including what is in their fields. By running a script in the page, a program can also read a password that is in a password field;</li>
      <li>take pictures of the pages, and read their console messages and network requests with the responses; and</li>
      <li>open, move and close tabs and windows, change and delete folders, favorites and Spaces, open addresses, click, type, upload files from your Mac, answer the dialogs of a page, and run scripts in a page with your signed-in session.</li>
    </ul>
    <p>While the switch is on, such a program can also open Shaar when it is closed.</p>
    <p>Shaar does not ask you before any of these steps, including before something is sent, bought or deleted. You set the rules in the AI program. Private windows are not available to AI programs.</p>
    <p><strong>What leaves your Mac.</strong> Shaar takes requests only from your macOS user account on the same Mac. They cannot come from the network. Shaar gives its answers to the program that asked, and sends nothing of this to Arcusis or to an AI provider. The AI program receives what it reads, however, and may send it to its publisher or to another provider, for example to process it with an AI model. That is governed by the terms and the privacy policy of that program. Read them before you turn this on.</p>
    <p><strong>What stays on your Mac.</strong> Shaar stores whether the switch is on and whether the pointer of agents is shown. If you quit Shaar while an AI program uses it, or if it closes for an update, it stores the time until it starts again. It keeps no list of what an AI program did. Pages that a program opens become part of the browsing data of the profile (Section 5), like the pages you open. Console messages and network requests that a program asks for are held in memory only. If you connect an AI program in Shaar's settings, Shaar adds an entry to the settings of that program on your Mac, which also lets it use Shaar without asking you each time. A picture that a program takes with Shaar's command-line tool is saved as a file on your Mac.</p>
    <p><strong>How to stop it.</strong> A tab that an AI program uses has a sign in the sidebar. “Stop AI in this tab” in the menu of that tab ends the access of all AI programs to it. That lasts until you allow it again, close the tab, turn the switch off or quit Shaar. Turning the switch off ends the access of all programs to every tab at once.</p>`;

function transmissions(): string {
  return `<h2 id="transmissions">6. Information Shaar sends to others</h2>
    <p>Shaar is a web browser. Most of its network traffic consists of requests to the websites you choose to visit. The following are the circumstances in which Shaar transmits information, and to whom.</p>

    <h3 id="websites">6.1 Websites you visit</h3>
    <p>When you visit a website, Shaar sends it the information that browsers send as a matter of course, including your IP address, the requested address, standard request headers, cookies that the website previously set, and information that the website reads through standard web interfaces. Shaar resolves website names through the DNS settings of your Mac. Where your DNS provider offers encrypted DNS (DNS-over-HTTPS), the engine may use it automatically. The website, and any service it embeds, processes this information under its own privacy policy.</p>

    <h3 id="updates">6.2 Software updates (Website Download Edition)</h3>
    <p>The Website Download Edition uses Sparkle to check for updates automatically, by default once a day. Each check is a request for the <a href="${appcast}">update feed</a>, which is hosted on GitHub Pages. The request contains your IP address and standard request information, including a user-agent string that identifies the versions of Shaar and Sparkle. Shaar does not enable Sparkle's optional system profile, so no information about your Mac's hardware or configuration is sent. If an update is available, Shaar asks you before downloading it from GitHub Releases, unless you have chosen to install updates automatically. Updates are verified with a cryptographic signature before installation.</p>
    <p>GitHub, Inc. processes these requests under the <a href="${githubPrivacy}">GitHub General Privacy Statement</a>. GitHub does not give us request logs for GitHub Pages. GitHub shows us only the total number of downloads of each release file.</p>

    <h3 id="app-store">6.3 Mac App Store Edition</h3>
    <p>Apple distributes and updates the Mac App Store Edition and processes your purchase and download under <a href="${applePrivacy}">Apple's Privacy Policy</a>. If you have chosen in macOS to share analytics with app developers, Apple may give us aggregated statistics and crash reports about the Mac App Store Edition. These do not identify you.</p>

    <h3 id="search">6.4 Search</h3>
    <p>When you submit a search from the address bar or from Nativ, Shaar sends your query to the search engine you have selected. Google is the default, and you can choose another search engine in Shaar's settings. Shaar does not send what you type to a search engine before you submit it, and it does not request search suggestions from a remote service.</p>

    <h3 id="extensions">6.5 Chrome Web Store and extensions</h3>
    <p>When you visit the Chrome Web Store or install an extension from it, Shaar connects to the Chrome Web Store and to Google's extension download service, and Google processes that request under the <a href="${googlePrivacy}">Google Privacy Policy</a>. Installed extensions may connect to their publishers' servers, and Shaar or the extension may check for updated versions of it. An extension can read and change the pages you allow it to access. Review an extension's permissions and privacy policy before you install it.</p>

    <h3 id="accounts">6.6 Connected accounts</h3>
    <p>If you connect a Google, Microsoft or Apple account to a profile, Shaar opens that provider's own sign-in page in the profile, and the provider handles your sign-in under its privacy policy. For Google accounts, Shaar also reads the list of signed-in accounts from Google using the cookies of that profile. Shaar then downloads the account's profile photo from the address the provider returned, without cookies or credentials. The account's name, email address and photo are stored only on your Mac.</p>

    <h3 id="handoff">6.7 Handoff</h3>
    <p>Shaar makes the address and title of the page in the active window available to Apple's Handoff, except in private windows, so that you can continue browsing on another Apple device signed in to the same Apple Account. Handoff is operated by Apple under <a href="${applePrivacy}">Apple's Privacy Policy</a>. You can turn it off in macOS System Settings, under General, AirDrop &amp; Handoff.</p>

    <h3 id="permissions">6.8 Website permissions and devices</h3>
    <p>A website may ask to use your camera, microphone, location, notifications or other capabilities, or to connect to a USB, serial, HID or Bluetooth device, to an app on your Mac or to a device on your local network. Shaar asks you before it grants a request, and macOS may ask as well. If you grant access, the data from the camera, microphone, location service or device goes to that website, not to Arcusis. You can review and revoke permissions in Shaar's site controls at any time. In the Mac App Store Edition, the app sandbox does not allow access to USB devices.</p>

    <h3 id="developer-tools">6.9 Developer tools</h3>
    <p>The Inspector can retrieve source maps for the page you are inspecting from the same origin as that page. If you copy page details for use with an AI tool, Shaar places them on your clipboard and sends them nowhere. If you enable the agent bridge, a tool running on your Mac can control one tab: it can read the page, its network responses and screenshots, run scripts in the page with your signed-in session, and reload the page or navigate within the same site. The agent bridge accepts connections only from your own Mac (<code>127.0.0.1</code>), is not available in private windows, and ends when you revoke it or after ten minutes.</p>

    ${aiPrograms}`;
}

function arcusisProcessing(): string {
  return `<h2 id="website-and-contact">7. Information we process through the Website and correspondence</h2>
    <h3 id="website">7.1 The Website</h3>
    <p>The Website is hosted on Cloudflare. When you visit it, Cloudflare processes your IP address, request headers and connection metadata to deliver the Website and to protect it against attacks and automated abuse, under the <a href="${cloudflarePrivacy}">Cloudflare Privacy Policy</a>. We have not enabled request logging for the Website. The Website uses no analytics, advertising or tracking technologies, embeds no third-party content, and loads its fonts, styles and scripts from its own domain. Its code sets no cookies. Cloudflare may set a strictly necessary security cookie to distinguish people from automated traffic.</p>
    <p>Download links on the Website lead to GitHub. When you follow them, GitHub processes your request under the <a href="${githubPrivacy}">GitHub General Privacy Statement</a>.</p>
    <h3 id="cookies">7.2 Cookies and similar technologies</h3>
    <p>The Website does not use cookies, local storage, web beacons, fingerprinting or similar technologies to recognize or track you. The only cookie that may be placed when you visit the Website is a security cookie set by Cloudflare, which is strictly necessary to protect the Website, does not identify you and expires within a short period. Because we use no optional cookies, we do not display a cookie consent banner. Shaar itself stores the cookies that websites you visit set, as described in Section 5, and you control them in Shaar's settings.</p>
    <h3 id="correspondence">7.3 Correspondence</h3>
    <p>If you email us, we process your email address, your name if you provide it, and the content of your message in order to respond. Our email is provided by Google Workspace. If you open an issue or a discussion on GitHub, it is public and is governed by GitHub's terms and privacy statement. Reports of security vulnerabilities should be submitted through a <a href="${contactAdvisory}">private GitHub security advisory</a>, which only you and the maintainers of Shaar can see.</p>

    <h2 id="purposes">8. Purposes, legal bases and retention</h2>
    <p>We process personal data only for the purposes, on the legal bases and for the periods set out below.</p>
    ${basesTable}
    <p>You are not under any legal obligation to provide personal data to us. If you do not provide your contact details, we will not be able to respond to your message. We do not make decisions based solely on automated processing that produce legal or similarly significant effects for you, and we do not use personal data for profiling.</p>

    <h2 id="disclosure">9. Disclosure of personal data</h2>
    <p>We disclose personal data only:</p>
    <ol type="a">
      <li>to our service providers, namely Cloudflare (Website hosting and security), Google (email) and GitHub (source code, releases and issue tracking), which process it on our behalf or under their own terms as described in this Policy;</li>
      <li>where required by law, regulation, legal process or an enforceable request of a public authority;</li>
      <li>where necessary to establish, exercise or defend legal claims, or to protect the rights, property or safety of Arcusis, our users or others;</li>
      <li>to a successor in connection with a merger, acquisition, reorganization or sale of all or part of our business, subject to this Policy; or</li>
      <li>with your consent.</li>
    </ol>
    <p>We do not sell personal data, we do not share personal data for cross-context behavioral advertising, and we have not done so in the preceding twelve months.</p>
    <p><strong>Requests from authorities.</strong> We disclose personal data to a public authority only when we are legally required to do so, after reviewing the request for legal validity and scope, and we disclose no more than the request lawfully requires. Where the law permits, we will notify the affected person before disclosure. Because Arcusis does not receive browsing data from Shaar, we are unable to provide it in response to any request.</p>
    <p><strong>Sensitive data.</strong> We do not intentionally collect special categories of personal data, such as data concerning health, religious belief or sexual orientation, or other sensitive personal information. Please do not include such data in messages you send us.</p>

    <h2 id="transfers">10. International transfers</h2>
    <p>Arcusis is established in Israel, which the European Commission and the United Kingdom have recognized as providing an adequate level of protection for personal data. Our service providers may process personal data in the United States and other countries. Where personal data originating in the European Economic Area, the United Kingdom or Switzerland is transferred to a country that has not been recognized as adequate, the transfer relies on the provider's certification under the EU-U.S. Data Privacy Framework and its UK and Swiss extensions, or on the standard contractual clauses approved for that purpose. Transfers of personal data from Israel comply with the Protection of Privacy (Transfer of Data to Databases Abroad) Regulations, 5761-2001.</p>

    <h2 id="security">11. Security</h2>
    <p>We protect the Services with measures appropriate to the risks involved. Shaar encrypts saved passwords, payment cards and cookies with a key held in your macOS Keychain. Releases of the Website Download Edition are signed with an Apple Developer ID and notarized by Apple, updates are verified with a signature before installation, and the Website is served only over HTTPS. No method of transmission or storage is completely secure, and we cannot guarantee absolute security.</p>
    <p>If we become aware of a security incident affecting personal data we hold, we will investigate it, take steps to contain it, and notify the competent supervisory authorities and affected individuals where and as Data Protection Laws require, including the Privacy Protection Authority in Israel. If we learn of a vulnerability in Shaar, we will address it through the process described on the <a href="/verification/">Security and verification</a> page and disclose it in a security advisory once a fix is available.</p>`;
}

function rightsAndClosing(): string {
  return `<h2 id="your-rights">12. Your rights</h2>
    <p>Depending on where you live, Data Protection Laws may give you some or all of the following rights in relation to the personal data we hold about you:</p>
    <ul>
      <li>to obtain confirmation of whether we process your personal data, and access to it;</li>
      <li>to have inaccurate or incomplete personal data corrected;</li>
      <li>to have your personal data erased;</li>
      <li>to restrict or object to our processing, including processing based on our legitimate interests;</li>
      <li>to receive personal data you provided to us in a structured, commonly used and machine-readable format, and to have it transmitted to another controller; and</li>
      <li>where processing is based on consent, to withdraw your consent at any time, without affecting the lawfulness of processing before the withdrawal.</li>
    </ul>
    <p><strong>Israel.</strong> Under the Protection of Privacy Law, 5741-1981, you may inspect personal data about you that is held in a database and ask us to correct or delete data that is inaccurate, incomplete, unclear or out of date. You may file a complaint with the Privacy Protection Authority.</p>
    <p><strong>European Economic Area, United Kingdom and Switzerland.</strong> You may lodge a complaint with the supervisory authority in the country where you live or work, or where an alleged infringement took place.</p>
    <p><strong>United States.</strong> If you are a resident of California or of another state with a comprehensive privacy law, you may have the right to know what personal data we have collected about you, to obtain a copy of it, to have it corrected or deleted, and to opt out of its sale, sharing for cross-context behavioral advertising, or use for targeted advertising. We do not engage in any of those activities. We will not discriminate against you for exercising your rights. If we decline your request, you may appeal by replying to our decision.</p>
    <p>The following table describes, in the categories used by the California Consumer Privacy Act, the personal information we have collected in the preceding twelve months. It also serves as our notice at collection.</p>
    ${legalTable(
      [
        "Category",
        "Collected in the preceding 12 months",
        "Source and business purpose",
        "Disclosed to",
      ],
      [
        [
          "Identifiers (name, email address, IP address)",
          "Yes, only when you email us or visit the Website",
          "From you or your browser, to respond to you and to deliver and secure the Website",
          "Service providers (Section 9)",
        ],
        [
          "Internet or other electronic network activity",
          "Yes, limited to requests to the Website",
          "From your browser, to deliver and secure the Website",
          "Cloudflare",
        ],
        [
          "Browsing history, search history, saved passwords and other data Shaar stores",
          "No. It remains on your Mac",
          "Not applicable",
          "Not applicable",
        ],
        [
          "Precise geolocation, biometric, financial or other sensitive information",
          "No",
          "Not applicable",
          "Not applicable",
        ],
      ],
    )}
    <p>We have not sold or shared any category of personal information.</p>
    <p><strong>Opt-out preference signals.</strong> We do not sell or share personal information or use it for targeted advertising, so there is nothing for a Global Privacy Control or Do Not Track signal to opt you out of. Shaar does not track you across websites regardless of these signals.</p>
    <p><strong>Representatives.</strong> Arcusis has not designated a representative in the European Union or the United Kingdom. If we designate one, we will identify it in this Policy.</p>
    <p>To exercise a right, email ${mailLink()}. We may ask for information necessary to verify your identity, and we will respond within the period required by applicable law. An authorized agent may submit a request on your behalf if we receive proof of the agent's authority. Because we do not hold the data that Shaar stores on your Mac, requests regarding that data are fulfilled by you directly, as described in Section 13.</p>

    <h2 id="deletion">13. Controlling and deleting data on your Mac</h2>
    <p>You can clear browsing data, remove a site's data and revoke site permissions in Shaar's settings and site controls, and delete a profile together with its data. To remove all data stored by Shaar, quit Shaar and delete the folders listed for your edition in Section 3. You may also delete the “Shaar Safe Storage” item in the Keychain Access app. Removing that item makes the passwords, payment cards and cookies that Shaar saved unreadable.</p>

    <h2 id="children">14. Children</h2>
    <p>The Services are not directed to children under the age of 13, or a higher age where required by the law of your country. We do not knowingly collect personal data from children. If you believe that a child has provided personal data to us, please contact us and we will delete it.</p>

    <h2 id="changes">15. Changes to this Policy</h2>
    <p>We may amend this Policy from time to time. We will publish the amended Policy on this page with a new effective date. If we make a material change, including any change that would cause Shaar to transmit additional personal data to us, we will announce it on the Website and in the release notes before the change takes effect, update the Mac App Store privacy label where required, and obtain your consent where Data Protection Laws require it. The complete history of this Policy is <a href="${changeHistory("privacy.ts")}">publicly available</a>.</p>

    <h2 id="contact">16. Contact</h2>
    <p>For questions about this Policy or to exercise your rights, contact ${company} at ${mailLink()}.</p>
    ${legalLinks("/privacy/")}`;
}

function body(): string {
  return [
    introduction(),
    definitionsAndScope(),
    onYourMac(),
    transmissions(),
    arcusisProcessing(),
    rightsAndClosing(),
  ].join("\n    ");
}

export function privacyPage(): SitePage {
  return {
    path: "/privacy/",
    title: "Privacy Policy",
    heading: "Privacy Policy",
    description:
      "How Arcusis LTD handles personal data in connection with the Shaar browser for macOS and its website. Shaar has no accounts, analytics or telemetry.",
    body: body(),
  };
}
