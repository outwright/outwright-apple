// SPDX-FileCopyrightText: Outwright contributors
// SPDX-License-Identifier: MIT OR Apache-2.0

import Foundation

extension EditorScript {
    /// What the script reads of the selection's formats for the bar, and how it tells an indent
    /// (WebKit's blockquote) from a quote. Its functions are called after the whole script ran.
    static let formats = """
        // What the selection declares: the paragraph it is in, and a format set on it or on what
        // holds it, inline or by a <font> element; never what the page's style sheet makes of it.
        const elementOf = (node) => (node && node.nodeType !== Node.ELEMENT_NODE ? node.parentElement : node);
        const blockOf = (element) => {
          const block = inBody(element) ? element.closest("div, p, h1, h2, h3, h4, h5, h6, li, pre") : null;
          return inBody(block) ? block : null;
        };
        // The element of the first text the selection takes: WebKit leaves a selection it formatted
        // starting at the end of the text before, or on the paragraph around the new span.
        const formattedAt = (current) => {
          if (!current || current.rangeCount === 0) return null;
          const range = current.getRangeAt(0);
          if (range.collapsed) return elementOf(range.startContainer);
          // From the selection's start, never from the top of what holds it (a long quoted thread).
          const walker = document.createTreeWalker(range.commonAncestorContainer, NodeFilter.SHOW_TEXT);
          walker.currentNode = range.startContainer;
          const first = range.startContainer.nodeType === Node.TEXT_NODE ? range.startContainer : walker.nextNode();
          for (let text = first, seen = 0; text && seen < 10000; text = walker.nextNode(), seen += 1) {
            if (!range.intersectsNode(text)) continue;
            if (text === range.startContainer && range.startOffset >= text.length) continue;
            if (!/\\S/.test(text.data)) continue;
            return elementOf(text);
          }
          return elementOf(range.startContainer);
        };
        // A paragraph's element by name; text straight in the body is Normal text.
        const blockName = (block) => (block ? block.localName : "div");
        const declared = (element, property, attribute) => {
          for (let at = element; inBody(at) && at !== document.body; at = at.parentElement) {
            const value = at.style ? at.style[property] : "";
            if (value) return String(value);
            if (at.localName === "font" && at.hasAttribute(attribute)) return at.getAttribute(attribute) || "";
          }
          return "";
        };
        // A quote, not an indent: an indent is WebKit's blockquote, a margin with no border; any
        // other blockquote (ours and Apple Mail's type="cite", another client's) is a quote.
        const isQuote = (element) => {
          const style = element.getAttribute("type") === "cite" ? "" : element.getAttribute("style") || "";
          return !(/border:\\s*none/i.test(style) && /margin/i.test(style));
        };
        // The blockquote holding this one, if any.
        const enclosing = (at) => (at.parentElement ? at.parentElement.closest("blockquote") : null);
        const quoteOf = (element) => {
          for (let at = element ? element.closest("blockquote") : null; at; at = enclosing(at)) {
            if (isQuote(at)) return at;
          }
          return null;
        };
        // In an indent (WebKit's blockquote that is no quote) or a list within a list.
        const indented = (element) => {
          if (!inBody(element)) return false;
          for (let at = element.closest("blockquote"); inBody(at); at = enclosing(at)) {
            if (!isQuote(at)) return true;
          }
          const list = element.closest("ul, ol");
          const outer = list && list.parentElement ? list.parentElement.closest("ul, ol") : null;
          return inBody(outer);
        };
        """
}
