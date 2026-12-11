// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import WebKit

/// In dark mode a picture of real size sits on a light plate, so a transparent one's dark lines stay
/// visible (an opaque one covers the plate). The app's own script marks each picture that has loaded
/// and is at least `minimum` pixels each way, as drawn and as made: a picture that never loaded, a
/// spacer (one pixel stretched) and a tracking pixel get no plate. The page's style paints the plate
/// on what is marked, in dark mode only (`DarkColors.pageStyle`).
enum PicturePlate {
    static let attribute = "data-outwright-plate"
    static let minimum = 16

    /// Runs in a content world of its own, so nothing in the message reaches it, and calls the DOM's
    /// own functions, so a message's element named like one cannot stand in for it. Linear: each
    /// picture is looked at when it loads, and the ones already loaded once.
    static let script = """
        (() => {
          const all = Document.prototype.querySelectorAll;
          const setAttribute = Element.prototype.setAttribute;
          const box = Element.prototype.getBoundingClientRect;
          const listen = EventTarget.prototype.addEventListener;
          const property = (name) => Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, name).get;
          const [complete, naturalWidth, naturalHeight] = ["complete", "naturalWidth", "naturalHeight"].map(property);
          const mark = (image) => {
            if (!(image instanceof HTMLImageElement) || !complete.call(image)) return;
            const drawn = box.call(image);
            const real = naturalWidth.call(image) >= \(minimum) && naturalHeight.call(image) >= \(minimum);
            if (real && drawn.width >= \(minimum) && drawn.height >= \(minimum)) {
              setAttribute.call(image, "\(attribute)", "");
            }
          };
          listen.call(document, "load", (event) => mark(event.target), true);
          for (const image of all.call(document, "img")) mark(image);
        })();
        """

    @MainActor
    static func install(in configuration: WKWebViewConfiguration) {
        configuration.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    }
}
