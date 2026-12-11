// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

/// What the owner pastes or drops, taken by the script itself so nothing reaches the page as the
/// browser would put it: HTML cleaned, text as text, pictures to the app as bytes (they come back as
/// `cid:` pictures), other files dropped attached, and a picture from the web fetched by the app
/// while such pictures don't show. A `blob:` picture that got in anyway is made a `cid:` one
/// before the body is read, or taken out.
extension EditorScript {
    static let paste = """
        // A paste's HTML as the page may hold it: nothing that runs, loads a page or sends a form,
        // and no id (the signature's marker is the owner's own).
        const unsafe = "script, iframe, frame, frameset, object, embed, applet, form, input, button, select, "
          + "textarea, link, meta, base, portal, noscript";
        const urlAttributes = ["href", "src", "action", "formaction", "xlink:href", "background", "poster"];
        const cleaned = (html) => {
          const template = document.createElement("template");
          template.innerHTML = html;
          for (const element of template.content.querySelectorAll(unsafe)) element.remove();
          for (const element of template.content.querySelectorAll("*")) {
            for (const attribute of Array.from(element.attributes)) {
              const name = attribute.name.toLowerCase();
              const value = attribute.value.replace(/[\\u0000-\\u0020\\u007f]/g, "").toLowerCase();
              const runs = urlAttributes.includes(name) && /^(javascript|vbscript|data:text):?/.test(value);
              if (name.startsWith("on") || name === "id" || name === "srcdoc" || name === "contenteditable"
                || name === "autofocus" || runs) {
                element.removeAttribute(attribute.name);
              }
            }
          }
          return template;
        };
        const clean = (html) => cleaned(html).innerHTML;
        const attributeText = (text) => String(text).replace(/&/g, "&amp;").replace(/"/g, "&quot;")
          .replace(/</g, "&lt;").replace(/>/g, "&gt;");
        const pictures = (ids) => ids.filter((id) => typeof id === "string")
          .map((id) => '<img src="cid:' + attributeText(id) + '">').join("");

        // Files go to the app as bytes: at most \(EditorMessage.picturesPerPaste) at once, each at most
        // \(EditorMessage.pictureBytes) bytes; the rest are counted, so the owner is told.
        const read = (file) => new Promise((done) => {
          const reader = new FileReader();
          reader.onload = () => {
            const text = String(reader.result || "");
            const comma = text.indexOf(",");
            done({ name: file.name || "", type: file.type || "", data: comma < 0 ? "" : text.slice(comma + 1) });
          };
          reader.onerror = () => done({});
          reader.readAsDataURL(file);
        });
        const within = (list, failed) => {
          const kept = [];
          for (const file of list) {
            if (kept.length >= \(EditorMessage.picturesPerPaste)) {
              failed.pastTheLimit = (failed.pastTheLimit || 0) + 1;
            } else if (file.size > \(EditorMessage.pictureBytes)) {
              failed.tooLarge = (failed.tooLarge || 0) + 1;
            } else {
              kept.push(file);
            }
          }
          return kept;
        };
        // Each file is read and sent on its own, so a large drop is never held whole at once; what
        // couldn't be taken goes with the first. The answers, in order: for a picture its content
        // id, null for one the app didn't add.
        const sendEach = async (kind, list, failed) => {
          const kept = within(list, failed);
          const answers = [];
          let counted = failed;
          const field = kind === "pasted" ? "pictures" : "files";
          for (const file of kept) {
            const one = await read(file);
            const answer = await ask(Object.assign({ kind, [field]: [one] }, counted));
            counted = {};
            answers.push(Array.isArray(answer) && typeof answer[0] === "string" ? answer[0] : null);
          }
          if (kept.length === 0 && Object.keys(failed).length > 0) {
            await ask(Object.assign({ kind, [field]: [] }, failed));
          }
          return answers;
        };
        const sendPictures = (list, failed) => sendEach("pasted", list, failed);
        const isPicture = (file) => /^image\\//i.test(file.type || "");
        // Pictures go in at `range`, other files are attached.
        const takeFiles = async (files, range) => {
          const shown = files.filter(isPicture);
          const others = files.filter((file) => !isPicture(file));
          if (shown.length > 0) {
            const ids = await sendPictures(shown, {});
            if (ids.some((id) => typeof id === "string")) {
              placeAt(range);
              exec("insertHTML", pictures(ids));
            }
          }
          if (others.length > 0) await sendEach("files", others, {});
        };

        // A paste's neutral colours (black, white and greys, for text and background) are the
        // appearance of the app it came from, light or dark, not the writer's choice: they go, so the
        // text follows the page and the message reads on a light or a dark background alike. Every
        // other colour stays. Each colour is resolved by the page itself, whatever its notation.
        const neutral = (value) => {
          const probe = document.createElement("span");
          probe.style.color = value;
          if (!probe.style.color) return false;
          document.documentElement.appendChild(probe);
          const parts = (getComputedStyle(probe).color.match(/[\\d.]+/g) || []).map(Number);
          probe.remove();
          if (parts.length < 3) return false;
          if (parts.length > 3 && parts[3] === 0) return false;
          return Math.max(parts[0], parts[1], parts[2]) - Math.min(parts[0], parts[1], parts[2]) <= 24;
        };
        const withoutAppearance = (template) => {
          for (const element of template.content.querySelectorAll("*")) {
            const style = element.style;
            if (style) {
              if (style.color && neutral(style.color)) style.removeProperty("color");
              if (style.backgroundColor && neutral(style.backgroundColor)) {
                style.removeProperty("background-color");
              }
              if (style.length === 0) element.removeAttribute("style");
            }
            const color = element.getAttribute("color");
            if (color !== null && neutral(color)) element.removeAttribute("color");
            const background = element.getAttribute("bgcolor");
            if (background !== null && neutral(background)) element.removeAttribute("bgcolor");
          }
          return template;
        };

        // HTML put in at `range`, cleaned. Where pictures from the web are allowed, the app fetches
        // those it holds and they go in as the message's own (a message embeds its pictures); where
        // they are not, nothing is fetched and they are left out, as is one the app can't have.
        const takeHTML = async (html, range) => {
          const template = withoutAppearance(cleaned(html));
          const remote = Array.from(template.content.querySelectorAll("img"))
            .filter((img) => /^https?:/i.test((img.getAttribute("src") || "").trim()));
          const asked = allowRemote ? remote.slice(0, \(EditorMessage.picturesPerPaste)) : [];
          for (const img of remote.slice(asked.length)) img.remove();
          if (asked.length > 0) {
            const ids = await ask({ kind: "remote", urls: asked.map((img) => img.getAttribute("src").trim()) });
            asked.forEach((img, index) => {
              const id = Array.isArray(ids) ? ids[index] : null;
              if (typeof id !== "string") {
                img.remove();
                return;
              }
              img.setAttribute("src", "cid:" + id);
              img.removeAttribute("srcset");
            });
          }
          placeAt(range);
          exec("insertHTML", template.innerHTML);
        };

        // What a paste or a drop holds: files, else HTML, else text.
        const take = (data, range) => {
          const files = Array.from(data.files || []);
          if (files.length > 0) return takeFiles(files, range);
          const html = data.getData("text/html");
          if (html) return takeHTML(html, range);
          const text = data.getData("text/plain");
          if (text) {
            placeAt(range);
            exec("insertText", text);
          }
          return null;
        };
        document.addEventListener("paste", (event) => {
          event.preventDefault();
          if (event.clipboardData) take(event.clipboardData, caretNow());
        }, true);

        // A drop from elsewhere goes where it was dropped; a drag inside the body moves as the
        // browser moves it.
        let dragging = false;
        document.addEventListener("dragstart", () => { dragging = true; }, true);
        document.addEventListener("dragend", () => { dragging = false; }, true);
        document.addEventListener("drop", (event) => {
          if (dragging) return;
          event.preventDefault();
          if (!event.dataTransfer) return;
          const point = document.caretRangeFromPoint
            ? document.caretRangeFromPoint(event.clientX, event.clientY) : null;
          const range = point && inBody(point.startContainer) ? point : caretNow();
          if (range) lastRange = range;
          take(event.dataTransfer, range);
        }, true);

        // A blob: picture in the body (one the browser put in itself) is made a cid: one, or taken
        // out when it can't be read: a blob: address is nothing to a recipient.
        const settleBlobs = async () => {
          const found = document.body ? Array.from(document.body.querySelectorAll('img[src^="blob:"]')) : [];
          if (found.length === 0) return;
          const blobs = await Promise.all(found.map((img) => fetch(img.getAttribute("src"))
            .then((answer) => answer.blob()).catch(() => null)));
          const sent = [];
          const files = [];
          blobs.forEach((blob, index) => {
            if (blob && isPicture(blob)) {
              sent.push(found[index]);
              files.push(blob);
            } else {
              found[index].remove();
            }
          });
          const failed = {};
          const kept = within(files, failed);
          const ids = await sendPictures(kept, failed);
          sent.forEach((img, index) => {
            const id = kept.includes(files[index]) ? ids[kept.indexOf(files[index])] : null;
            if (typeof id === "string") {
              img.setAttribute("src", "cid:" + id);
            } else {
              img.remove();
            }
          });
          edited = true;
        };

        """
}
