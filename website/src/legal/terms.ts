// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, type SitePage } from "../content";
import { appleStandardEula, company, contactIssues, relatedLinks, updatedLine } from "./shared";

function body(): string {
  return `<aside class="callout"><h2>Which terms apply to me</h2><p><strong>Mac App Store edition:</strong> Apple's Standard Licensed Application End User License Agreement (<a href="${appleStandardEula}">read it on apple.com</a>) applies, with ${company} as the Application Provider. <strong>Website download:</strong> the terms on this page apply. For both, the Shaar source code is licensed to you under the <a href="/license/#mpl">Mozilla Public License 2.0</a>.</p></aside>
    ${updatedLine()}

    <h2 id="app-store">Mac App Store edition</h2>
    <p>Apple licenses apps in the Mac App Store, and Shaar uses Apple's Standard EULA, not a custom one. It covers the scope of your license, consent to technical data, termination, warranty and liability limits, export rules and governing law. It also states that Apple is not responsible for maintenance, support or claims about the app, which ${company} handles.</p>
    <p>The Standard EULA notes that its limits on copying and modification do not apply to open-source components. The Shaar source code under MPL-2.0 and the third-party components listed in the <a href="/copyright/">copyright and notices</a> keep the licenses given there. Nothing in the Standard EULA takes away rights that those licenses give you.</p>
    <p>Questions, complaints or claims about Shaar go to ${company} through <a href="${contactIssues}">GitHub issues</a>. Sensitive matters go through a private security advisory as described in the <a href="/privacy/#contact">privacy policy</a>.</p>

    <h2 id="direct-download">Website download</h2>
    <h3>1. License to use</h3>
    <p>${company} grants you a free, non-exclusive, worldwide license to install and use the Shaar app that you download from this website or from <a href="${repository}/releases">GitHub Releases</a>, on Macs that you own or control, for personal or business use. You do not buy the app and ${company} keeps its rights in it.</p>
    <h3>2. Source code and open-source licenses</h3>
    <p>The Shaar source code is available under the <a href="/license/#mpl">Mozilla Public License 2.0</a>. If you use, change or share that source code, MPL-2.0 governs what you do with it. These terms apply to the app we distribute and do not limit any right MPL-2.0 gives you. The Chromium engine and other components remain under their own licenses; see the <a href="/copyright/">copyright and notices</a>.</p>
    <h3>3. Names and logos</h3>
    <p>MPL-2.0 does not license the Shaar and ${company} names or logos. You may use them to refer to the app accurately. Do not suggest that your modified build is the official Shaar or that ${company} endorses it.</p>
    <h3>4. Public beta</h3>
    <p>Shaar is in public beta. It can contain bugs and missing features, and it may change or stop without notice. ${company} has no fixed support window and does not promise security updates.</p>
    <h3>5. Websites, extensions and your responsibility</h3>
    <p>Shaar lets you open websites and install extensions from other parties. Those sites and extensions have their own terms and privacy policies, and ${company} is not responsible for them or for content you open. You are responsible for how you use Shaar and for following the law where you live.</p>
    <h3>6. Updates</h3>
    <p>The website download checks for updates through Sparkle, as the <a href="/privacy/#network-requests">privacy policy</a> describes. Updates are covered by these terms.</p>
    <h3>7. No warranty</h3>
    <p>To the extent the law allows, ${company} provides Shaar "as is" and "as available", without warranties of any kind, including fitness for a particular purpose, merchantability, security and non-infringement.</p>
    <h3>8. Limit of liability</h3>
    <p>To the extent the law allows, ${company} is not liable for indirect, incidental, special or consequential damages, or for lost data, profits or business, arising from the use of Shaar. If you are a consumer, this does not remove any right that the law of your country gives you and that cannot be excluded.</p>
    <h3>9. Ending these terms</h3>
    <p>You can stop at any time by deleting the app. ${company} may end your license if you break these terms. Sections 2, 3, 7 and 8 continue to apply after that.</p>
    <h3>10. Export and sanctions</h3>
    <p>Shaar uses standard encryption provided by Chromium and macOS. You must follow export, sanctions and trade laws that apply to you, and you must not use Shaar if you are barred from receiving it under them.</p>
    <h3>11. Changes</h3>
    <p>${company} may update these terms. The date at the top shows the latest version, and the <a href="${repository}/commits/production/website/src/legal/terms.ts">change history</a> is public.</p>

    ${relatedLinks([
      ["/legal/", "Legal hub"],
      ["/privacy/", "Privacy policy"],
      ["/copyright/", "Copyright and notices"],
      [appleStandardEula, "Apple's Standard EULA"],
    ])}`;
}

export function termsPage(): SitePage {
  return {
    path: "/terms/",
    title: "Terms and EULA",
    heading: "Terms and EULA",
    description:
      "Apple's Standard EULA covers the Mac App Store edition of Shaar. These terms cover the website download. The source code is licensed under MPL-2.0.",
    body: body(),
  };
}
