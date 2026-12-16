// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, type SitePage } from "../content";
import {
  appleStandardEula,
  changeHistory,
  company,
  legalLinks,
  mailLink,
  updatedLine,
} from "./shared";

function preamble(): string {
  return `${updatedLine()}
    <p>This Software License Agreement (the “<strong>Agreement</strong>”) is a legal agreement between you and ${company}, a company incorporated in Israel (“<strong>Arcusis</strong>”, “<strong>we</strong>”, “<strong>us</strong>” or “<strong>our</strong>”), governing your use of the Shaar web browser for macOS. PLEASE READ IT CAREFULLY. BY DOWNLOADING, INSTALLING OR USING THE SOFTWARE, YOU AGREE TO BE BOUND BY THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT DOWNLOAD, INSTALL OR USE THE SOFTWARE. If you use the Software on behalf of an organization, you represent that you are authorized to accept this Agreement on its behalf, and “you” includes that organization.</p>
    <aside class="callout"><h2>Which terms apply to you</h2><p><strong>Mac App Store Edition:</strong> your license to use the Software is governed by Apple's <a href="${appleStandardEula}">Licensed Application End User License Agreement</a>, as described in Section 2. <strong>Website Download Edition:</strong> this Agreement governs. <strong>Both editions:</strong> the source code of Shaar is licensed under the <a href="/license/#mpl">Mozilla Public License 2.0</a>, and Section 3 applies to you.</p></aside>`;
}

function definitions(): string {
  return `<h2 id="definitions">1. Definitions</h2>
    <ul>
      <li>“<strong>Software</strong>” means the Shaar web browser for macOS in executable form, as distributed by Arcusis, including its browser engine, its accompanying files and any Updates.</li>
      <li>“<strong>Website Download Edition</strong>” means the Software as obtained from the website at <a href="/">shaar.arcusis.com</a> (the “<strong>Website</strong>”) or from <a href="${repository}/releases">GitHub Releases</a>.</li>
      <li>“<strong>Mac App Store Edition</strong>” means the Software as obtained from Apple's Mac App Store.</li>
      <li>“<strong>Open Source Components</strong>” means the source code of Shaar and any other component of the Software that is licensed under an Open Source License.</li>
      <li>“<strong>Open Source License</strong>” means the Mozilla Public License 2.0 and any other license listed on the <a href="/copyright/">Copyright, trademarks and notices</a> page or in the Software's credits.</li>
      <li>“<strong>Updates</strong>” means any patch, fix, new version or other modification of the Software that Arcusis makes available to you.</li>
      <li>“<strong>Marks</strong>” means the names “Shaar” and “Arcusis”, the Shaar and Arcusis logos and app icons, and any other trademark, service mark or trade dress of Arcusis.</li>
      <li>“<strong>Third-Party Services</strong>” means websites, web content, browser extensions, search engines, identity providers, platforms and other services that are not provided by Arcusis.</li>
    </ul>`;
}

function editionsAndOpenSource(): string {
  return `<h2 id="app-store">2. Mac App Store Edition</h2>
    <p>2.1 If you obtained the Mac App Store Edition, your license to use it is granted under, and governed by, Apple's <a href="${appleStandardEula}">Licensed Application End User License Agreement</a> (the “<strong>Standard EULA</strong>”), with Arcusis as the Application Provider. Nothing in this Agreement amends the Standard EULA or limits your rights under it.</p>
    <p>2.2 As the Standard EULA provides, Arcusis, and not Apple, is solely responsible for the Mac App Store Edition and its content, for any maintenance and support, and for addressing any claim by you or a third party relating to it. Questions, complaints and claims should be addressed to Arcusis at ${mailLink()}.</p>
    <p>2.3 Section 3 applies to the Mac App Store Edition. The Standard EULA expressly preserves the terms of open-source licenses that govern open-source components of a licensed application.</p>
    <p>2.4 Sections 4 to 18 apply only to the Website Download Edition.</p>

    <h2 id="open-source">3. Open Source Licenses</h2>
    <p>3.1 The source code of Shaar is available at <a href="${repository}">${repository.replace("https://", "")}</a> and is licensed under the <a href="/license/#mpl">Mozilla Public License 2.0</a> (“<strong>MPL-2.0</strong>”). The browser engine is based on Chromium, which is licensed under a BSD-style license, and the Software includes other components licensed under the Open Source Licenses identified on the <a href="/copyright/">Copyright, trademarks and notices</a> page and in the Software at <code>chrome://credits</code>.</p>
    <p>3.2 Your use, modification and distribution of each Open Source Component are governed by its Open Source License. Nothing in this Agreement or in the Standard EULA limits any right that an Open Source License grants you, or imposes any restriction that an Open Source License prohibits. If this Agreement conflicts with an Open Source License with respect to an Open Source Component, the Open Source License prevails to the extent of the conflict.</p>
    <p>3.3 An Open Source License does not grant any right to use the Marks. Section 6 governs the Marks.</p>`;
}

function licenseAndUse(): string {
  return `<h2 id="license">4. License grant</h2>
    <p>4.1 Subject to your compliance with this Agreement, Arcusis grants you a personal, worldwide, non-exclusive, non-transferable, non-sublicensable, royalty-free and revocable license to download, install and use the Website Download Edition, for personal or internal business purposes, on any Apple-branded computer that you own or control.</p>
    <p>4.2 The Software is licensed, not sold. Arcusis and its licensors retain all right, title and interest in the Software that is not expressly granted to you by this Agreement or by an Open Source License.</p>

    <h2 id="restrictions">5. Restrictions</h2>
    <p>Except as permitted by an Open Source License, you must not:</p>
    <ol type="a">
      <li>remove, alter or obscure any copyright, license, trademark or other proprietary notice in the Software;</li>
      <li>distribute a modified version of the Software under the Marks, or represent that a modified version is the official Software or is provided or endorsed by Arcusis;</li>
      <li>use the Software in violation of any applicable law, or to infringe or misappropriate the rights of any person;</li>
      <li>interfere with, disrupt or place an unreasonable load on the update service or any other service that Arcusis uses to provide the Software; or</li>
      <li>use the Software to operate systems where a failure of the Software could lead to death, personal injury or severe physical or environmental damage.</li>
    </ol>

    <h2 id="trademarks">6. Trademarks</h2>
    <p>The Marks are trademarks of Arcusis. This Agreement does not grant you any right to use the Marks, except to refer to the Software accurately. If you distribute a modified version of the Software, you must give it a different name and icon, and you may state that it is “based on Shaar” only together with a clear statement that it is not provided or endorsed by Arcusis. All other trademarks are the property of their respective owners.</p>

    <h2 id="updates">7. Updates</h2>
    <p>7.1 The Website Download Edition checks for Updates automatically, as described in the <a href="/privacy/#updates">Privacy Policy</a>, and installs an Update after you approve it or, if you so choose, automatically. Updates are governed by this Agreement unless they are accompanied by a different agreement.</p>
    <p>7.2 Arcusis is not obliged to provide Updates, maintenance or support, and may modify, suspend or discontinue the Software, any of its features, or the update service at any time. Some Third-Party Services may stop working with versions of the Software that are not up to date.</p>

    <h2 id="beta">8. Pre-release software</h2>
    <p>The Software is currently offered as a public beta. It may contain errors, lack features, behave differently from its documentation, and lose or corrupt data. You should keep separate copies of any data that is important to you.</p>

    <h2 id="third-party">9. Third-Party Services</h2>
    <p>The Software enables you to access Third-Party Services. Arcusis does not control, endorse or assume responsibility for any Third-Party Service or its content, availability, accuracy, security or privacy practices, and your use of a Third-Party Service is governed by its own terms and privacy policy. A browser extension can read and change the pages you allow it to access, and you install extensions at your own risk.</p>

    <h2 id="privacy">10. Privacy</h2>
    <p>The <a href="/privacy/">Privacy Policy</a> describes what data the Software stores on your Mac, which network requests it makes, and how Arcusis handles personal data.</p>

    <h2 id="feedback">11. Feedback</h2>
    <p>If you give Arcusis suggestions, ideas or other feedback about the Software, Arcusis may use it for any purpose without obligation or compensation to you. Contributions of code to the Shaar source code are governed by MPL-2.0 and by the contribution terms of the repository, not by this Section.</p>`;
}

function disclaimers(): string {
  return `<h2 id="warranty">12. Disclaimer of warranties</h2>
    <p>12.1 TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE SOFTWARE IS PROVIDED “AS IS” AND “AS AVAILABLE”, WITH ALL FAULTS AND WITHOUT WARRANTY OF ANY KIND. ARCUSIS AND ITS LICENSORS DISCLAIM ALL WARRANTIES, CONDITIONS AND REPRESENTATIONS, WHETHER EXPRESS, IMPLIED OR STATUTORY, INCLUDING ANY IMPLIED WARRANTIES OR CONDITIONS OF MERCHANTABILITY, SATISFACTORY QUALITY, FITNESS FOR A PARTICULAR PURPOSE, ACCURACY, QUIET ENJOYMENT AND NON-INFRINGEMENT.</p>
    <p>12.2 WITHOUT LIMITING SECTION 12.1, ARCUSIS DOES NOT WARRANT THAT THE SOFTWARE WILL MEET YOUR REQUIREMENTS, OPERATE WITHOUT INTERRUPTION OR ERROR, BE FREE OF VULNERABILITIES OR HARMFUL CODE, PROTECT YOU AGAINST MALICIOUS WEBSITES OR CONTENT, OR PRESERVE YOUR DATA, OR THAT DEFECTS WILL BE CORRECTED.</p>

    <h2 id="liability">13. Limitation of liability</h2>
    <p>13.1 TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, IN NO EVENT SHALL ARCUSIS, ITS AFFILIATES OR LICENSORS, OR THEIR DIRECTORS, OFFICERS, EMPLOYEES OR CONTRACTORS BE LIABLE FOR ANY INDIRECT, INCIDENTAL, SPECIAL, CONSEQUENTIAL, EXEMPLARY OR PUNITIVE DAMAGES, OR FOR ANY LOSS OF PROFITS, REVENUE, GOODWILL, DATA OR BUSINESS, OR COST OF SUBSTITUTE GOODS OR SERVICES, ARISING OUT OF OR IN CONNECTION WITH THIS AGREEMENT OR THE SOFTWARE, HOWEVER CAUSED AND UNDER ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, TORT (INCLUDING NEGLIGENCE), STRICT LIABILITY OR OTHERWISE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGES.</p>
    <p>13.2 TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE TOTAL AGGREGATE LIABILITY OF ARCUSIS ARISING OUT OF OR IN CONNECTION WITH THIS AGREEMENT OR THE SOFTWARE SHALL NOT EXCEED ONE HUNDRED U.S. DOLLARS (USD 100).</p>
    <p>13.3 Nothing in this Agreement excludes or limits liability for death or personal injury caused by negligence, for fraud or fraudulent misrepresentation, for gross negligence or willful misconduct, or for any other liability that cannot be excluded or limited under applicable law.</p>

    <h2 id="indemnity">14. Indemnification</h2>
    <p>To the extent permitted by applicable law, you will indemnify and hold harmless Arcusis and its directors, officers and employees from and against any third-party claim, and any resulting loss, liability, damage and reasonable expense (including reasonable legal fees), arising out of your breach of this Agreement or your violation of any law or third-party right in connection with your use of the Software. This Section does not apply to you to the extent you are a consumer and the law of your country of residence prohibits it.</p>`;
}

function closing(): string {
  return `<h2 id="termination">15. Term and termination</h2>
    <p>15.1 This Agreement applies from the time you first download, install or use the Software until terminated. You may terminate it at any time by deleting all copies of the Software in your possession or control.</p>
    <p>15.2 Arcusis may terminate this Agreement and your license under Section 4 if you materially breach this Agreement. On termination, you must stop using and delete the Software. Your rights under an Open Source License survive termination and continue under the terms of that license.</p>
    <p>15.3 Sections 3, 6 and 11 to 20, and any other provision that by its nature is intended to survive, survive termination.</p>

    <h2 id="export">16. Export control and sanctions</h2>
    <p>The Software contains encryption technology and may be subject to the export control and sanctions laws of Israel, the United States and other countries. You represent that you are not located in a country or territory that is subject to a comprehensive embargo, and that you are not identified on any list of prohibited or restricted parties maintained under those laws. You must not export, re-export or transfer the Software in violation of those laws.</p>

    <h2 id="governing-law">17. Governing law and jurisdiction</h2>
    <p>17.1 This Agreement and any dispute or claim arising out of or in connection with it or the Software, including non-contractual disputes or claims, are governed by the laws of the State of Israel, without regard to its conflict-of-laws rules. The United Nations Convention on Contracts for the International Sale of Goods does not apply.</p>
    <p>17.2 The competent courts of Israel have exclusive jurisdiction over any such dispute or claim, and you and Arcusis submit to the personal jurisdiction of those courts. Arcusis may nevertheless seek injunctive or other equitable relief to protect its intellectual property rights in any court of competent jurisdiction.</p>
    <p>17.3 If you are a consumer habitually resident in the European Union, the United Kingdom or another country whose law gives consumers mandatory rights, this Section does not deprive you of the protection of the mandatory provisions of the law of that country or of your right to bring proceedings in its courts.</p>

    <h2 id="consumers">18. Consumer rights</h2>
    <p>Some jurisdictions do not allow the exclusion of implied warranties or the exclusion or limitation of certain damages. To the extent that the law of your jurisdiction does not permit them, the exclusions and limitations in Sections 12 to 14 do not apply to you, and you may have additional rights that this Agreement cannot change.</p>

    <h2 id="changes">19. Changes to this Agreement</h2>
    <p>Arcusis may amend this Agreement by publishing an amended version on this page with a new effective date. If an amendment materially reduces your rights, we will announce it on the Website or in the release notes at least thirty days before it takes effect. An amendment applies to versions of the Software released after its effective date. If you do not agree to an amendment, you must stop using those versions. The complete history of this Agreement is <a href="${changeHistory("terms.ts")}">publicly available</a>.</p>

    <h2 id="general">20. General</h2>
    <p>20.1 <strong>Entire agreement.</strong> This Agreement, together with the Privacy Policy and the Open Source Licenses, constitutes the entire agreement between you and Arcusis regarding the Website Download Edition and supersedes any prior understanding regarding it.</p>
    <p>20.2 <strong>Severability.</strong> If any provision of this Agreement is held invalid or unenforceable, it will be enforced to the maximum extent permissible and the remaining provisions will remain in full force and effect.</p>
    <p>20.3 <strong>No waiver.</strong> A failure or delay by Arcusis to enforce any provision of this Agreement is not a waiver of its right to do so later.</p>
    <p>20.4 <strong>Assignment.</strong> You may not assign or transfer this Agreement without the prior written consent of Arcusis. Arcusis may assign this Agreement in connection with a merger, acquisition, reorganization or sale of all or part of its business.</p>
    <p>20.5 <strong>Force majeure.</strong> Arcusis is not liable for any failure or delay caused by events beyond its reasonable control.</p>
    <p>20.6 <strong>Language.</strong> This Agreement is written in English. If it is translated, the English version prevails to the extent permitted by law.</p>
    <p>20.7 <strong>Notices.</strong> Arcusis may give you notice by publishing it on the Website or in the release notes. You may give notice to Arcusis at ${mailLink()}.</p>

    <h2 id="contact">21. Contact</h2>
    <p>Questions about this Agreement may be sent to ${company} at ${mailLink()}.</p>
    ${legalLinks("/terms/")}`;
}

function body(): string {
  return [
    preamble(),
    definitions(),
    editionsAndOpenSource(),
    licenseAndUse(),
    disclaimers(),
    closing(),
  ].join("\n    ");
}

export function termsPage(): SitePage {
  return {
    path: "/terms/",
    title: "Software License Agreement",
    heading: "Software License Agreement",
    description:
      "The license agreement for the Shaar browser for macOS. Apple's Standard EULA governs the Mac App Store Edition, and the source code is licensed under MPL-2.0.",
    body: body(),
  };
}
