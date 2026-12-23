# DevTools panel stream

The engine can record the console and the requests of one tab without its own Developer Tools. The app asks through `pageRecordRequest` of `ChromiumBridge` (open, close, read the content of one answer) and gets every event through `onDevToolsPanelEvent`. The bridge only passes on events of a regular tab that is in the named profile and window; private tabs have no counterpart.

What the engine source says (patches `0017` to `0059` on `shaar_devtools_panel.cc`; read, not measured):

- A tab has one recording. Opening it again answers with the same `leaseID`. It ends when the tab closes or moves to another window; the next open then gives a new `leaseID`.
- A new recording begins with what the console of the page still holds.
- Events have no time. Texts are cut at 4 KB, and at most 256 events wait at once; an events-dropped notice says that some are gone. It does not end the recording.
- An uncaught error only says "Uncaught" and where it was. The message is in `exceptionDetails.exception.description`, which the branch for `Runtime.exceptionThrown` in `shaar_devtools_panel.cc` does not copy.
- Values of the headers with cookies and sign-in data are replaced before they reach the app.
- The content of an answer can be read up to 1 MB, for requests since the last page load. That leaves out the page itself.
- Only the main page and frames in its process are covered.
- The recording also switches on the debugger of the engine. A page that runs the statement `debugger` stands still until the recording ends. The app cannot prevent that today: the engine accepts neither `Debugger.setSkipAllPauses` nor `Debugger.resume`. The smallest change is one more command in the list that `PanelClient::Attach` in `shaar_devtools_panel.cc` sends, right after `Debugger.enable` (which patch `0058` adds): `Debugger.setSkipAllPauses` with `skip: true`. It should then only count for this recording and leave the pauses of the Developer Tools alone.

Related: [[Engine_Module_devtools]], [[Shaar_DevTools_Hebrew_RTL]], [[Shaar_DevTools_SwiftUI_Retirement]].
