// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// The editing script: ours, run in the editor's world (`EditorConfiguration.world`), where the
/// page's content can neither see nor reach it. It applies the formatting bar's commands with
/// WebKit's editing commands, reports the selection's state and the body (`interval` after the
/// owner pauses, at most every `longestWait` while they type on, so a large body is read seldom,
/// and "edited" at once on the first keystroke), puts pictures in at the caret, swaps the
/// signature, and takes every paste and drop itself (`EditorScript+Paste`).
enum EditorScript {
    /// How long the script waits after a change before it reads the body and reports it.
    static let interval = 300
    /// The longest a change waits to be reported while the owner keeps typing.
    static let longestWait = 2_000

    /// The script, for a page where pictures from the web are allowed (`allowRemote`) or not.
    static func source(allowRemote: Bool) -> String {
        "(() => {\n\"use strict\";\nconst allowRemote = \(allowRemote);\n" + core + paste + api + "})();\n"
    }

    private static let core = """
        const bridge = window.webkit.messageHandlers.\(EditorConfiguration.bridgeName);
        const post = (message) => { try { return bridge.postMessage(message); } catch (error) { return null; } };
        // A message whose answer is awaited; null when it failed.
        const ask = async (message) => {
          try { return await bridge.postMessage(message); } catch (error) { return null; }
        };
        const exec = (name, value) => document.execCommand(name, false, value === undefined ? null : value);
        const inBody = (node) => !!node && !!document.body && document.body.contains(node);

        // What the body holds, read at most once per report: a large body costs its serialisation.
        const hasContent = () => {
          const body = document.body;
          if (!body) return false;
          if (body.querySelector("img")) return true;
          return /\\S/.test(body.textContent || "");
        };
        // Whether the owner changed the body since the page loaded: a body only read is not taken
        // in place of the one it started as.
        let edited = false;
        const content = () => ({
          html: document.body ? document.body.innerHTML : "", hasContent: hasContent(), edited,
        });

        // A change is reported once the owner pauses, and at most every longestWait while they
        // type on; the first change of each wait is told at once, without the body.
        let timer = null;
        let since = 0;
        const report = async () => {
          if (timer !== null) { clearTimeout(timer); timer = null; }
          await settleBlobs();
          post(Object.assign({ kind: "change" }, content()));
        };
        const changed = () => {
          const now = Date.now();
          if (timer === null) {
            since = now;
            post({ kind: "edited" });
          } else {
            clearTimeout(timer);
          }
          timer = setTimeout(report, Math.max(0, Math.min(\(interval), since + \(longestWait) - now)));
        };

        // The caret's last place in the body, so a picture goes where it was after the focus went.
        let lastRange = null;
        let lastSelection = "";
        const selection = () => {
          const current = getSelection();
          let node = current && current.rangeCount > 0 ? current.anchorNode : null;
          if (node && node.nodeType !== Node.ELEMENT_NODE) node = node.parentElement;
          const inside = inBody(node) ? node : null;
          const list = inside ? inside.closest("ul, ol") : null;
          const link = inside ? inside.closest("a[href]") : null;
          return {
            kind: "selection",
            bold: document.queryCommandState("bold"),
            italic: document.queryCommandState("italic"),
            underline: document.queryCommandState("underline"),
            list: list ? (list.localName === "ol" ? "numbered" : "bullet") : "",
            link: link ? link.getAttribute("href") || "" : "",
            range: !!inside && !current.isCollapsed,
          };
        };
        const reportSelection = (always) => {
          const now = selection();
          const key = JSON.stringify(now);
          if (!always && key === lastSelection) return;
          lastSelection = key;
          post(now);
        };
        document.addEventListener("selectionchange", () => {
          const current = getSelection();
          if (current && current.rangeCount > 0 && inBody(current.anchorNode)) {
            lastRange = current.getRangeAt(0).cloneRange();
          }
          reportSelection(false);
        });
        document.addEventListener("input", () => { edited = true; changed(); });

        // Whether the owner is writing in the body, told when it changes.
        let lastFocus = null;
        const reportFocus = () => {
          const now = document.hasFocus() && !!document.body && document.activeElement === document.body;
          if (now === lastFocus) return;
          lastFocus = now;
          post({ kind: "focus", focused: now });
        };
        const focusChanged = () => setTimeout(reportFocus, 0);
        document.addEventListener("focusin", focusChanged);
        document.addEventListener("focusout", focusChanged);
        window.addEventListener("focus", focusChanged);
        window.addEventListener("blur", focusChanged);

        // The caret back where it was when the selection has left the body; at the body's end
        // when it never was in it.
        const restoreCaret = () => {
          const current = getSelection();
          if (current && current.rangeCount > 0 && inBody(current.anchorNode)) return;
          let range = lastRange;
          if (!range || !inBody(range.startContainer)) {
            range = document.createRange();
            range.selectNodeContents(document.body);
            range.collapse(false);
          }
          current.removeAllRanges();
          current.addRange(range);
        };
        // Where something taken now goes once it is ready: the caret's place as it is now.
        const caretNow = () => {
          const current = getSelection();
          const inside = current && current.rangeCount > 0 && inBody(current.anchorNode);
          return inside ? current.getRangeAt(0).cloneRange() : lastRange;
        };
        const placeAt = (range) => {
          const current = getSelection();
          if (!current) return;
          if (range && inBody(range.startContainer)) {
            current.removeAllRanges();
            current.addRange(range);
          } else {
            restoreCaret();
          }
        };

        """

    private static let api = """
        const commands = { bold: "bold", italic: "italic", underline: "underline",
          bulletList: "insertUnorderedList", numberedList: "insertOrderedList" };

        globalThis.outwrightEditor = Object.freeze({
          apply(name, value, text) {
            restoreCaret();
            if (name === "link") {
              const current = getSelection();
              if (!value) {
                exec("unlink");
              } else if (current.isCollapsed) {
                const shown = text ? String(text) : value;
                exec("insertHTML", '<a href="' + attributeText(value) + '">' + attributeText(shown) + "</a>");
              } else {
                exec("createLink", value);
              }
            } else if (commands[name]) {
              exec(commands[name]);
            }
            reportSelection(true);
          },
          insertPicture(id) {
            restoreCaret();
            exec("insertHTML", pictures([id]));
          },
          // The owner's signature: the first marked one outside a quote. Where there is none, the
          // new one is added at the end when asked (the message started without one).
          replaceSignature(html, add) {
            const signature = Array.from(document.querySelectorAll("div#Signature"))
              .find((element) => !element.closest("blockquote"));
            if (signature) {
              signature.innerHTML = clean(html);
            } else {
              if (!add || !document.body) return false;
              const added = document.createElement("div");
              added.id = "Signature";
              added.innerHTML = clean(html);
              if (!/\\S/.test(added.textContent || "") && !added.querySelector("img")) return false;
              document.body.appendChild(added);
            }
            edited = true;
            changed();
            return true;
          },
          async content() {
            await settleBlobs();
            return content();
          },
          // The caret where it last was in the body; at the top, above the signature, when it never
          // was there.
          focus() {
            if (!document.body) return;
            const back = lastRange && inBody(lastRange.startContainer) ? lastRange : null;
            document.body.focus();
            const current = getSelection();
            if (!current) return;
            current.removeAllRanges();
            if (back) {
              current.addRange(back);
            } else {
              current.collapse(document.body, 0);
            }
          },
        });

        """
}
