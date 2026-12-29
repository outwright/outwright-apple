// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What the controller calls in the script (`outwrightEditor`): the formatting bar's commands, a
/// picture at the caret, the signature swapped, the body read, the focus given.
extension EditorScript {
    static let api = """
        const commands = { bold: "bold", italic: "italic", underline: "underline", strikethrough: "strikeThrough",
          bulletList: "insertUnorderedList", numberedList: "insertOrderedList", indent: "indent",
          outdent: "outdent", clearFormatting: "removeFormat" };
        const blocks = new Set(["div", "h1", "h2", "h3"]);
        const sizes = new Set(["2", "3", "5", "6"]);
        const alignments = { left: "justifyLeft", center: "justifyCenter", right: "justifyRight" };
        // A command that writes inline styles, not <font> or <b>: font, size, colour, alignment.
        const styled = (name, value) => {
          exec("styleWithCSS", true);
          try { exec(name, value); } finally { exec("styleWithCSS", false); }
        };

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
            } else if (name === "style") {
              if (blocks.has(value)) exec("formatBlock", "<" + value + ">");
            } else if (name === "font") {
              styled("fontName", value || "inherit");
            } else if (name === "size") {
              if (sizes.has(value)) styled("fontSize", value);
            } else if (name === "colour") {
              styled("foreColor", value || "inherit");
            } else if (name === "align") {
              if (alignments[value]) styled(alignments[value]);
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
            const parts = Array.from(document.querySelectorAll("div#Signature"))
              .filter((element) => !quoteOf(element));
            const signature = parts[0];
            if (signature) {
              // Through the editing commands, so Undo (⌘Z) takes the swap back as one step and
              // what was typed before stays on the undo stack beneath it.
              const selection = getSelection();
              const kept = selection.rangeCount ? selection.getRangeAt(0).cloneRange() : null;
              const whole = document.createRange();
              const cleaned = clean(html);
              // An indent of one of its lines splits the signature: the part moved into WebKit's
              // blockquote keeps the marker or loses it. The signature is then all from its first
              // part (or the indent holding it) through the indents and marked parts right after.
              const topOf = (element) => {
                let at = element;
                while (at.parentElement && at.parentElement !== document.body) at = at.parentElement;
                return at;
              };
              const isIndent = (element) => element.localName === "blockquote" && !isQuote(element);
              const top = topOf(signature);
              let end = top;
              for (let next = end.nextElementSibling, seen = 0; next && seen < 1000;
                next = next.nextElementSibling, seen += 1) {
                if (!isIndent(next) && !next.matches("div#Signature") && !next.querySelector("div#Signature")) break;
                end = next;
              }
              if (isIndent(top) || end !== top) {
                whole.setStartBefore(isIndent(top) ? top : signature);
                whole.setEndAfter(end);
                selection.removeAllRanges();
                selection.addRange(whole);
                // WebKit keeps the first block it deletes (the marked part) and puts what is
                // inserted in it: the content alone, so the marker stays once.
                if (cleaned) {
                  exec("insertHTML", cleaned);
                } else {
                  exec("delete");
                }
              } else {
                whole.selectNodeContents(signature);
                selection.removeAllRanges();
                selection.addRange(whole);
                if (cleaned) {
                  exec("insertHTML", cleaned);
                } else {
                  exec("delete");
                }
              }
              selection.removeAllRanges();
              if (kept && inBody(kept.startContainer) && !parts.some((part) => part.contains(kept.startContainer))) {
                selection.addRange(kept);
              }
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
