const MarkdownIt = require('markdown-it');
const { getFrontMatterInfo } = require('obsidian');
const { readableText } = require('../../vscode-read-aloud/text');

const markdown = new MarkdownIt({ html: true });
const chapterHeadings = ':is(h1, h2, h3)[data-heading]';

markdown.inline.ruler.before('link', 'obsidian-wikilink', (state, silent) => {
  const start = state.pos;
  if (!state.src.startsWith('[[', start) && !state.src.startsWith('![[', start)) return false;
  const link = /^!?\[\[([^\n\]]+)\]\]/.exec(state.src.slice(start, state.posMax));
  if (!link) return false;
  if (!silent) {
    const [target, alias] = link[1].replace(/\\\|/g, '|').split('|');
    const label = target.split('/').at(-1).replace(/\.md(?=#|$)/i, '').replaceAll('#', ' ').trim();
    const imageSize = state.src[start] === '!' && /^\d+(?:x\d+)?$/.test(alias);
    state.pending += alias && !imageSize ? alias : label;
  }
  state.pos += link[0].length;
  return true;
});

markdown.inline.ruler.before('link', 'obsidian-comment', state => {
  if (!state.src.startsWith('%%', state.pos)) return false;
  const end = state.src.indexOf('%%', state.pos + 2);
  if (end < 0 || end + 2 > state.posMax) return false;
  state.pos = end + 2;
  return true;
});

markdown.block.ruler.before('paragraph', 'obsidian-comment-block', (state, start, end, silent) => {
  const lineStart = state.bMarks[start] + state.tShift[start];
  if (!state.src.startsWith('%%', lineStart) || state.sCount[start] - state.blkIndent >= 4) return false;
  const closing = state.src.indexOf('%%', lineStart + 2);
  if (closing < 0) return false;
  let line = start;
  while (line < end && closing >= state.eMarks[line]) line++;
  if (line === end || state.src.slice(closing + 2, state.eMarks[line]).trim()) return false;
  if (!silent) state.line = line + 1;
  return true;
}, { alt: ['paragraph', 'blockquote'] });

markdown.core.ruler.before('inline', 'obsidian-callout', state => {
  for (const [index, token] of state.tokens.entries()) {
    if (token.type !== 'blockquote_open') continue;
    const title = state.tokens[index + 2];
    if (title?.type === 'inline') {
      title.content = title.content.replace(/^\[!([\w-]+)\][+-]?[ \t]*([^\n]*)/, (_, type, label) => label || type);
    }
  }
});

function markdownText(source, document = false) {
  if (document) source = source.slice(getFrontMatterInfo(source).contentStart);
  return readableText(source, 'markdown', text => markdown.render(text));
}

function headingsInSource(source) {
  const normalized = source.replace(/\r\n?/g, '\n');
  const content = normalized.slice(getFrontMatterInfo(normalized).contentStart);
  const firstLine = normalized.slice(0, normalized.length - content.length).split('\n').length - 1;
  return markdown.parse(content, {})
    .filter(token => token.type === 'heading_open' && token.level === 0)
    .map(token => ({ line: firstLine + token.map[0], level: Number(token.tag.slice(1)) }));
}

function chapterText(source, section, index) {
  const headings = headingsInSource(source);
  const chapter = headings.filter(heading => heading.level <= 3 &&
    heading.line >= section.lineStart && heading.line <= section.lineEnd)[index];
  if (!chapter) throw new Error('找不到这个章节，请刷新阅读视图后重试。');
  const next = headings.find(heading => heading.line > chapter.line && heading.level <= chapter.level);
  return markdownText(source.split(/\r\n?|\n/).slice(chapter.line, next?.line).join('\n'));
}

function sourceSelection(editor) {
  return editor.listSelections().map(({ anchor, head }) => {
    const from = editor.posToOffset(anchor);
    const to = editor.posToOffset(head);
    return { from: Math.min(from, to), to: Math.max(from, to) };
  }).filter(({ from, to }) => from !== to)
    .sort((a, b) => a.from - b.from)
    .map(({ from, to }) => editor.getRange(editor.offsetToPos(from), editor.offsetToPos(to)))
    .join('\n');
}

const block = /^(ADDRESS|ARTICLE|ASIDE|BLOCKQUOTE|BR|DD|DIV|DT|FIGCAPTION|FIGURE|H[1-6]|HR|LI|OL|P|PRE|SECTION|TABLE|TD|TH|TR|UL)$/;
const skip = 'button, input, script, style, svg, [hidden], [aria-hidden="true"], .collapse-indicator, .heading-collapse-indicator, .copy-code-button';

function appendVisibleText(node, parts) {
  if (node.nodeType === 3) {
    parts.push(node.data);
    return;
  }
  if (node.nodeType === 1 && node.matches(skip)) return;
  const isBlock = block.test(node.nodeName);
  if (isBlock) parts.push('\n');
  if (node.nodeName === 'IMG') parts.push(node.getAttribute('alt') || '');
  for (const child of node.childNodes) appendVisibleText(child, parts);
  if (isBlock) parts.push('\n');
}

function previewSelection(preview) {
  const selection = preview.ownerDocument.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed) return '';
  if (!preview.contains(selection.anchorNode) || !preview.contains(selection.focusNode)) return '';
  const parts = [];
  appendVisibleText(selection.getRangeAt(0).cloneContents(), parts);
  return parts.join('').replace(/\n[ \t\n]*\n/g, '\n\n').trim();
}

module.exports = { chapterHeadings, chapterText, markdownText, previewSelection, sourceSelection };
