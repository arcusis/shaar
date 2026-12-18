# Web payments: PaymentRequest, Google Pay and Apple Pay

Issue #3938. The fix is in patch 0186 and the layer module `payments`. It ships in engine 67 (`157.0.8103.51-shaar.67`); engines 65 and 66 refuse every sheet.

## Why checkout failed

Through engine 65, `PaymentRequest.show()` failed in every Shaar tab with `AbortError: Cannot show PaymentRequest UI in a preview page or a background tab.` Chromium's `PaymentRequest::Show()` asks `ChromePaymentRequestDelegate::IsBrowserWindowActive()`, which checks whether Chromium's own browser window is active. Shaar never shows that window: `CreateHiddenBrowser` hides every `BrowserView`, and the page view moves into Shaar's window (see [[Native_Window_Ownership]]). So the answer was always no. If it had been yes, the sheet would still have opened unseen, because `constrained_window::ShowWebModalDialogViews` attaches it to the same hidden `BrowserView`. The iCloud passkey dialog had the same problem, fixed by patch 0063.

Google Pay depends on this path. On desktop Chrome, `pay.google.com/gp/p/js/pay.js` calls `new PaymentRequest([{supportedMethods: "https://google.com/pay"}])` and `show()` from `loadPaymentData`. The Google Pay sheet is a payment handler inside that dialog. It does not open a popup. Stripe's Payment Request Button and other checkouts that offer Google Pay call the same API.

Apple Pay is different. Chromium has no `ApplePaySession`. The Apple Pay JS SDK (`applepay.cdn-apple.com/jsapi/1.latest/apple-pay-sdk.js`) adds its own `ApplePaySession` and opens an in-page modal with an `applepaycode` iframe that shows the "Pay with iPhone" QR code. It constructs a `PaymentRequest` for `https://apple.com/apple-pay` but never calls `show()`. In the hidden harness on engine 65 it reaches the same point as Chrome: the modal opens and the iframe answers `paymentRequestCreatedMsgResponse`. Sites that check only for a native `ApplePaySession` hide Apple Pay in every Chromium browser, Chrome included.

Not the cause: the GN args (payments are compiled in), the Mojo binding (`canMakePayment()` and `hasEnrolledInstrument()` give the same answers as Chrome), popup routing, `window.opener`, permissions policy and the payment feature policy. Domain substitution changes the browser's built-in Google Pay constants (`https://9oo91e.qjz9zk/pay`). That does not affect pages that pass `https://google.com/pay`, because desktop payment apps are found from the method's own manifest.

## Engine change (patch 0186, layer `payments/`)

- `shaar::payments::HostsPage(contents)` is true when the page view is not inside a views widget but has a top-level `NSWindow`. That is the same test patch 0063 uses.
- `IsBrowserWindowActive()` asks `IsHostWindowActive()` for such pages. The sheet may open only when the host window is visible and not minimized and the page is `Visibility::VISIBLE`. Hidden, minimized, background and fully covered tabs are still refused. Chrome also requires its window to be key; Shaar does not, because macOS reports the page as visible only when it is the selected tab of an unoccluded window.
- `PaymentRequestDialogView` and `SecurePaymentConfirmationDialogView` use `shaar::payments::ShowDialog()` for such pages. It creates the dialog with the page view as parent, centred at the top of the page, and `PositionDialog()` keeps it there when the payment handler grows the sheet. Stock pages keep `ShowWebModalDialogViews`.
- Views makes a widget parented to a bare `NSView` a top-level window, so `ShowDialog()` also calls `addChildWindow:ordered:` on Shaar's window. The sheet then moves, hides and closes with that window instead of floating on its own.
- Layer tests: `payments/shaar_payments_unittest.cc` (window rule and sheet bounds). Source checks: `Tests/ShaarEngineSourceBuildTests/test_payment_sheet_host_window_patch.py`.

## Verification

`scripts/test-payment-request.py` (registry runner `payment-request`) serves a loopback checkout page and runs `ShaarVerification --probe-payments` in English and Hebrew. With the window hidden, a trusted click must still be refused as a background tab. With the window shown as an invisible rendering surface (alpha 0, click-through, ordered front), a trusted click must open a sheet window. `SurfaceGuard` (`ProbeSurfaceGuard.swift`, shared with the platform parity probe) keeps that window off screen and records it. On engines 65 and 66 the shown case fails with the background-tab error, which is the red result for #3938. On engine 67 the sheet opens as a `NativeWidgetMacNSWindow` child of Shaar's window, in English and Hebrew, and the hidden case is still refused. The fixture page offers only `basic-card`, so after the sheet opens `show()` ends with `NotSupportedError`.

`--probe-payments` takes a JSON case list. With `--probe-allow-remote` it also opens https pages, which is how the reproduction ran against `gpay-live-demo.web.app/basic.html`, `applepaydemo.apple.com` and a Stripe page. Remote pages refuse the trusted probe click, so those cases use a script click (`"synthetic": true`). `PaymentRequest.show()` is allowed once per page without user activation, which is enough to reach the window check. Use one probe launch per case: a second `show()` in the same browser fails with "Another PaymentRequest UI is already showing". On engine 67, pay.js on a loopback page and `gpay-live-demo.web.app` both leave `show()` pending with the sheet attached to Shaar's window; `applepaydemo.apple.com` is unchanged (SDK modal with the `applepaycode` iframe, no native `ApplePaySession`).

A case with `captureAfterSeconds` writes `<case>-sheet.png`: Shaar's window and its child windows, moved off every display, made opaque only while there, imaged one by one with `CGWindowListCreateImage` and composited. `SurfaceGuard.withUnconstrainedSurface` stops AppKit from pulling the titled window back on screen. Shaar's own views come out, but Chromium does not paint the page or the sheet while the window is off screen, so those areas are blank. A window below the desktop level images as fully transparent. The sheet's class, parent and frame in the report are the evidence, not the picture.

The proof stops where a wallet takes over. Completing a payment needs a signed-in Google account or an iPhone with Apple Pay, and the probe has neither. Real merchant checkouts such as AliExpress need a signed-in account before the payment step.

Related: [[Native_Window_Ownership]], [[Engine_Source_Build]], [[Verification_Harness]].
