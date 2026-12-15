const MarkdownIt = require('markdown-it');
const { Parser } = require('htmlparser2');

const markdown = new MarkdownIt({ html: true });
const breaks = new Set(['p', 'div', 'li', 'td', 'th', 'tr', 'pre', 'br', 'hr',
  'section', 'blockquote', 'summary', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6']);
const hidden = new Set(['script', 'style', 'template', 'head']);

function readableText(source, language, render = input => markdown.render(input)) {
  const text = source.replace(/\r\n?/g, '\n').trim();
  if (text.length > 40000 || (text.length > 20000 && [...text].length > 20000)) {
    throw new Error('一次最多朗读 20,000 个字符。请选中较短的一段，再点「朗读选区」。');
  }
  if (language !== 'markdown') return text;

  // Read the rendered labels, including inline code and image descriptions.
  // Parsing in memory never executes embedded HTML or fetches a linked resource.
  const parts = [];
  let hiddenDepth = 0;
  const parser = new Parser({
    onopentag(name, attributes) {
      if (hidden.has(name)) hiddenDepth++;
      if (hiddenDepth > 0) return;
      if (breaks.has(name)) parts.push('\n');
      if (name === 'img' && attributes.alt) parts.push(attributes.alt);
    },
    ontext(content) {
      if (hiddenDepth === 0) parts.push(content);
    },
    onclosetag(name) {
      if (hidden.has(name)) hiddenDepth--;
      if (hiddenDepth === 0 && breaks.has(name)) parts.push('\n');
    },
  });
  parser.end(render(text));
  return parts.join('').replace(/\n[ \t\n]*\n/g, '\n\n').trim();
}

module.exports = { readableText };
