// Installed into MPE's desktop preview render callback by scripts/mpe.py.
function attachChapterButtons(preview, speak) {
  const headings = Array.from(preview.querySelectorAll('h1, h2, h3'))
    .filter(heading => !heading.closest('pre, code, [hidden], [aria-hidden="true"]'));
  const blocks = /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|BR|CAPTION|DD|DIV|DL|DT|FIGCAPTION|FIGURE|H[1-6]|HR|LI|OL|P|PRE|SECTION|TABLE|TD|TH|TR|UL)$/;
  const skip = 'button,script,style,template,textarea,select,svg,[hidden],[aria-hidden="true"],.header-anchor,.code-chunk-btn-group';

  function appendText(node, parts) {
    if (node.nodeType === Node.TEXT_NODE) {
      parts.push(node.data);
      return;
    }
    if (node.nodeType === Node.ELEMENT_NODE && node.matches(skip)) return;
    const block = blocks.test(node.nodeName);
    if (block) parts.push('\n');
    if (node.nodeName === 'IMG') parts.push(node.getAttribute('alt') || '');
    for (const child of node.childNodes) appendText(child, parts);
    if (block) parts.push('\n');
  }

  for (const [index, heading] of headings.entries()) {
    if (heading.querySelector(':scope > .leo-read-section')) continue;
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'leo-read-section';
    button.textContent = '朗读本节';
    button.setAttribute('aria-label', '朗读本节 · ' + heading.textContent.trim());
    // MPE's click-to-reveal uses mousedown. Keep focus and scrolling in the preview.
    button.addEventListener('mousedown', event => event.stopPropagation());
    button.addEventListener('click', event => {
      event.preventDefault();
      event.stopPropagation();
      if (!event.isTrusted || !preview.contains(heading)) return;
      const range = document.createRange();
      range.selectNodeContents(preview);
      range.setStartBefore(heading);
      for (let next = index + 1; next < headings.length; next++) {
        if (headings[next].tagName <= heading.tagName) {
          range.setEndBefore(headings[next]);
          break;
        }
      }
      const parts = [];
      appendText(range.cloneContents(), parts);
      const text = parts.join('').replace(/\n[ \t\n]*\n/g, '\n\n').trim();
      // One extra character is sufficient for the extension to report an oversized section.
      speak(text.slice(0, 40002));
    });
    heading.appendChild(button);
  }
}
