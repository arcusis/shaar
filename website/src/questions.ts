// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import { repository } from "./content";

export interface Question {
  question: string;
  answer: string;
}

export const commonQuestions: Question[] = [
  {
    question: "Is Shaar free?",
    answer: `Yes. There is no paid version and no account. The <a href="${repository}">source code</a> is public under the Mozilla Public License 2.0.`,
  },
  {
    question: "Which extensions work?",
    answer:
      "Shaar installs extensions from the Chrome Web Store. We have not tested every one. They do not run in private windows or on pages that open in the web engine of macOS.",
  },
  {
    question: "Is my data sent anywhere?",
    answer:
      'Shaar has no accounts, no analytics and no telemetry, and we do not receive your tabs, history or passwords. Shaar does connect to the websites you visit, to the search engine you choose, to GitHub to look for updates, and to Google when you use the Chrome Web Store. The <a href="/privacy/">Privacy Policy</a> lists everything.',
  },
];

export function questionList(questions: Question[]): string {
  return questions.map(({ question, answer }) => `<h3>${question}</h3><p>${answer}</p>`).join("");
}
