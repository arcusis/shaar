// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository, type SitePage } from "../content";
import { changeHistory, company, legalLinks, mailLink, updatedLine, websiteHost } from "./shared";

function opening(): string {
  return `${updatedLine()}
    <p>These Website Terms of Use (the “<strong>Terms</strong>”) govern your access to and use of the website at <a href="/">${websiteHost}</a> and its pages (the “<strong>Website</strong>”), which is operated by ${company}, a company incorporated in Israel (“<strong>Arcusis</strong>”, “<strong>we</strong>”, “<strong>us</strong>” or “<strong>our</strong>”). BY ACCESSING OR USING THE WEBSITE, YOU AGREE TO THESE TERMS. IF YOU DO NOT AGREE, DO NOT USE THE WEBSITE.</p>

    <h2 id="scope">1. Scope</h2>
    <p>1.1 These Terms apply to the Website only. Your use of the Shaar web browser (the “<strong>Software</strong>”), including any copy you download through the Website, is governed by the <a href="/terms/">Software License Agreement</a> or, for the Mac App Store Edition, by Apple's Standard EULA as described in that agreement.</p>
    <p>1.2 The <a href="/privacy/">Privacy Policy</a> describes how we handle personal data in connection with the Website.</p>

    <h2 id="eligibility">2. Eligibility</h2>
    <p>You may use the Website only if you are at least 13 years old, or the higher minimum age required by the law of your country. If you are under the age of majority where you live, you may use the Website only with the involvement of a parent or legal guardian, who agrees to these Terms on your behalf.</p>`;
}

function content(): string {
  return `<h2 id="content">3. Website content</h2>
    <p>3.1 The Website, including its text, graphics, images, screenshots, videos, logos, design, layout and software, and the selection and arrangement of its content (the “<strong>Content</strong>”), is owned by Arcusis or its licensors and is protected by copyright, trademark and other intellectual property laws.</p>
    <p>3.2 Subject to these Terms, Arcusis grants you a limited, non-exclusive, non-transferable and revocable license to access the Website and to view, download and print Content for your personal or internal business use in connection with the Software.</p>
    <p>3.3 Content that is published under an open-source or other public license, including the source code of the Software and of the Website, which is available at <a href="${repository}">${repository.replace("https://", "")}</a> under the Mozilla Public License 2.0, is governed by that license, and nothing in these Terms limits the rights that license grants. Section 3.2 governs all other Content.</p>
    <p>3.4 Except as permitted by Section 3.2 or by such a license, you must not copy, reproduce, modify, distribute, publicly display or create derivative works of the Content without the prior written consent of Arcusis.</p>

    <h2 id="acceptable-use">4. Acceptable use</h2>
    <p>You must not, and must not attempt to:</p>
    <ol type="a">
      <li>use the Website in violation of any applicable law or regulation, or to infringe the rights of any person;</li>
      <li>gain unauthorized access to the Website or to the systems and networks that host it, or test their vulnerability other than as permitted by our <a href="/verification/">security policy</a>;</li>
      <li>disrupt, overload or impair the Website, including by denial-of-service attacks or by sending automated requests at a volume that a person using a conventional browser could not;</li>
      <li>introduce viruses, malware or other harmful code;</li>
      <li>frame or mirror the Website, or misrepresent the source of any Content, in a manner that suggests a relationship with or endorsement by Arcusis that does not exist;</li>
      <li>distribute, on any other website or service, software that you represent as the Software but that is not the unmodified Software published by Arcusis; or</li>
      <li>impersonate Arcusis or any other person.</li>
    </ol>

    <h2 id="downloads">5. Downloads</h2>
    <p>Copies of the Software are hosted on GitHub. Before installing a download, you should verify it as described on the <a href="/verification/">Security and verification</a> page. Arcusis is not responsible for copies of the Software obtained from any source other than the Website, GitHub Releases or the Mac App Store.</p>

    <h2 id="third-party">6. Third-party websites and services</h2>
    <p>The Website contains links to websites and services operated by third parties, including GitHub, Apple and the Chrome Web Store. Arcusis does not control and is not responsible for them, and a link does not imply endorsement. Your use of a third-party website or service is governed by its own terms and privacy policy.</p>

    <h2 id="trademarks">7. Trademarks</h2>
    <p>“Shaar”, “Arcusis” and the related logos and icons are trademarks of Arcusis. You may not use them without the prior written consent of Arcusis, except to refer accurately to Arcusis and its products. Other names and marks shown on the Website are the property of their respective owners and are used for identification only. See <a href="/copyright/#trademarks">Copyright, trademarks and notices</a>.</p>

    <h2 id="feedback">8. Feedback</h2>
    <p>If you send Arcusis comments, suggestions or ideas about the Website or the Software, Arcusis may use them for any purpose without obligation or compensation to you. Do not send Arcusis anything that you regard as confidential.</p>

    <h2 id="infringement">9. Copyright complaints</h2>
    <p>Arcusis respects the intellectual property rights of others. If you believe that Content infringes your copyright or other rights, please follow the procedure in the <a href="/copyright/#infringement">Copyright, trademarks and notices</a>.</p>`;
}

function disclaimers(): string {
  return `<h2 id="disclaimer">10. Disclaimer</h2>
    <p>TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE WEBSITE AND THE CONTENT ARE PROVIDED “AS IS” AND “AS AVAILABLE”, WITHOUT WARRANTY OF ANY KIND, WHETHER EXPRESS, IMPLIED OR STATUTORY, INCLUDING ANY IMPLIED WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, ACCURACY, AVAILABILITY AND NON-INFRINGEMENT. ARCUSIS DOES NOT WARRANT THAT THE WEBSITE WILL BE UNINTERRUPTED, SECURE OR FREE OF ERRORS OR HARMFUL COMPONENTS, OR THAT THE CONTENT IS COMPLETE, ACCURATE OR CURRENT. INFORMATION ON THE WEBSITE ABOUT FEATURES, COMPATIBILITY AND RELEASE PLANS IS PROVIDED FOR INFORMATION ONLY AND MAY CHANGE WITHOUT NOTICE.</p>

    <h2 id="liability">11. Limitation of liability</h2>
    <p>11.1 TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, IN NO EVENT SHALL ARCUSIS, ITS AFFILIATES OR LICENSORS, OR THEIR DIRECTORS, OFFICERS, EMPLOYEES OR CONTRACTORS BE LIABLE FOR ANY INDIRECT, INCIDENTAL, SPECIAL, CONSEQUENTIAL, EXEMPLARY OR PUNITIVE DAMAGES, OR FOR ANY LOSS OF PROFITS, REVENUE, GOODWILL OR DATA, ARISING OUT OF OR IN CONNECTION WITH THE WEBSITE OR THESE TERMS, HOWEVER CAUSED AND UNDER ANY THEORY OF LIABILITY, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGES.</p>
    <p>11.2 TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE TOTAL AGGREGATE LIABILITY OF ARCUSIS ARISING OUT OF OR IN CONNECTION WITH THE WEBSITE OR THESE TERMS SHALL NOT EXCEED ONE HUNDRED U.S. DOLLARS (USD 100).</p>
    <p>11.3 Nothing in these Terms excludes or limits liability for death or personal injury caused by negligence, for fraud, for gross negligence or willful misconduct, or for any other liability that cannot be excluded or limited under applicable law.</p>

    <h2 id="indemnity">12. Indemnification</h2>
    <p>To the extent permitted by applicable law, you will indemnify and hold harmless Arcusis and its directors, officers and employees from and against any third-party claim, and any resulting loss, liability, damage and reasonable expense (including reasonable legal fees), arising out of your breach of these Terms or your misuse of the Website. This Section does not apply to you to the extent you are a consumer and the law of your country of residence prohibits it.</p>`;
}

function closing(): string {
  return `<h2 id="suspension">13. Suspension and termination</h2>
    <p>Arcusis may modify, suspend or discontinue the Website or any part of it at any time, and may suspend or block your access to the Website if you breach these Terms. Sections 3.4 and 8 to 19 survive any termination of your access.</p>

    <h2 id="availability">14. Availability and linking</h2>
    <p>14.1 The Website is operated from Israel. Arcusis makes no representation that the Website or the Software is appropriate or available for use in every location, and you access the Website on your own initiative and are responsible for compliance with local law.</p>
    <p>14.2 You may link to the Website, provided that you do so in a way that is fair and lawful, does not damage the reputation of Arcusis or take advantage of it, and does not suggest any form of association, approval or endorsement on the part of Arcusis that does not exist.</p>

    <h2 id="disputes">15. Dispute resolution</h2>
    <p>15.1 Before bringing any claim against Arcusis arising out of or in connection with the Website or these Terms, you agree to send a written description of the claim to ${mailLink()} and to give Arcusis sixty days to try to resolve it informally. This Section does not prevent either party from seeking urgent injunctive relief.</p>
    <p>15.2 To the extent permitted by applicable law, any claim arising out of or in connection with the Website or these Terms must be brought within one year after the cause of action arises. Otherwise the claim is permanently barred.</p>

    <h2 id="governing-law">16. Governing law and jurisdiction</h2>
    <p>16.1 These Terms and any dispute or claim arising out of or in connection with them or the Website, including non-contractual disputes or claims, are governed by the laws of the State of Israel, without regard to its conflict-of-laws rules. The competent courts of Israel have exclusive jurisdiction over any such dispute or claim.</p>
    <p>16.2 If you are a consumer habitually resident in the European Union, the United Kingdom or another country whose law gives consumers mandatory rights, this Section does not deprive you of the protection of the mandatory provisions of the law of that country or of your right to bring proceedings in its courts. To the extent that the law of your jurisdiction does not permit the exclusions and limitations in Sections 10 to 12 and 15.2, they do not apply to you.</p>

    <h2 id="notices">17. Electronic communications and notices</h2>
    <p>You consent to receive communications from Arcusis electronically, including by publication on the Website and by email if you have written to us. Electronic communications satisfy any legal requirement that a communication be in writing. You may give notice to Arcusis at ${mailLink()}.</p>

    <h2 id="changes">18. Changes to these Terms</h2>
    <p>Arcusis may amend these Terms by publishing amended Terms on this page with a new effective date. Amended Terms apply from their effective date to your subsequent use of the Website. The complete history of these Terms is <a href="${changeHistory("website-terms.ts")}">publicly available</a>.</p>

    <h2 id="general">19. General</h2>
    <p>These Terms constitute the entire agreement between you and Arcusis regarding the Website. If any provision is held invalid or unenforceable, it will be enforced to the maximum extent permissible and the remaining provisions will remain in full force and effect. A failure or delay by Arcusis to enforce any provision is not a waiver of its right to do so later. You may not assign these Terms. Arcusis may assign them in connection with a merger, acquisition, reorganization or sale of all or part of its business. Nothing in these Terms creates a partnership, joint venture, agency or employment relationship, or confers rights on any third party. Headings are for convenience only, and “including” means “including without limitation”. These Terms are written in English, and if they are translated, the English version prevails to the extent permitted by law.</p>

    <h2 id="contact">20. Contact</h2>
    <p>Questions about these Terms may be sent to ${company} at ${mailLink()}.</p>
    ${legalLinks("/website-terms/")}`;
}

export function websiteTermsPage(): SitePage {
  return {
    path: "/website-terms/",
    title: "Website Terms of Use",
    heading: "Website Terms of Use",
    description: `The terms that govern use of the Shaar website at ${websiteHost}, operated by ${company}.`,
    body: [opening(), content(), disclaimers(), closing()].join("\n    "),
  };
}
