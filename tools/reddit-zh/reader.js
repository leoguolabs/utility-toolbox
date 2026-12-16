const selector = [
  'shreddit-post [slot="title"]', 'shreddit-post [slot="text-body"] p',
  'shreddit-post [slot="text-body"] li:not(:has(p))',
  'shreddit-comment [slot="comment"] p', 'shreddit-comment [slot="comment"] li:not(:has(p))',
  '[data-testid="post-title"]', 'a[data-testid="post-title-text"]',
  '.thing a.title', '.thing .usertext-body .md p'
].join(',');
const visible = new Set();
const completed = new WeakMap();
let active = false;
let running = false;
let timer;
let generation = 0;

function source(element) {
  const copy = element.cloneNode(true);
  copy.querySelectorAll('.reddit-zh-output,script,style').forEach(node => node.remove());
  return copy.textContent.trim();
}

function schedule() {
  if (active && !running && !document.hidden && !timer) {
    timer = setTimeout(run, 250);
  }
}

const viewport = new IntersectionObserver(entries => {
  for (const entry of entries) {
    if (entry.isIntersecting) visible.add(entry.target);
    else visible.delete(entry.target);
  }
  schedule();
});

function scan(root) {
  if (!(root instanceof Element)) return;
  const targets = [...root.querySelectorAll(selector)];
  if (root.matches(selector)) targets.push(root);
  for (const element of targets) {
    if (!element.parentElement?.closest(selector)) viewport.observe(element);
  }
}

const changes = new MutationObserver(records => {
  for (const record of records) {
    for (const node of record.addedNodes) scan(node);
  }
  schedule();
});

function render(element, text, translation) {
  if (!element.isConnected || source(element) !== text) return;
  const output = document.createElement('span');
  output.className = 'reddit-zh-output';
  output.lang = 'zh-CN';
  output.style.cssText = 'display:block;margin:0.32em 0;line-height:1.6;border-inline-start:2px solid #18a58d;padding-inline-start:.65em;white-space:pre-wrap;overflow-wrap:anywhere';
  output.textContent = translation;
  element.append(output);
  completed.set(element, text);
}

async function run() {
  timer = null;
  if (!active || running || document.hidden) return;
  const batch = [];
  let length = 0;
  for (const element of visible) {
    if (!element.isConnected) {
      visible.delete(element);
      continue;
    }
    if (element.closest('form,pre,code,[contenteditable],shreddit-ad-post,[hidden]') ||
        element.querySelector('shreddit-spoiler, .md-spoiler-text') || !element.checkVisibility()) continue;
    const text = source(element);
    const previous = element.querySelector(':scope > .reddit-zh-output');
    if (previous && completed.get(element) === text) continue;
    previous?.remove();
    if (!/\p{L}/u.test(text) || /^https?:\/\/\S+$/.test(text)) continue;
    const han = text.match(/\p{Script=Han}/gu)?.length || 0;
    if (han && han * 3 >= text.match(/\p{L}/gu).length && !/[ぁ-ヿ]/.test(text)) continue;
    if (batch.length && length + text.length > 6000) break;
    batch.push({ element, text });
    length += text.length;
    if (batch.length === 10 || length >= 6000) break;
  }
  if (!batch.length) return;
  running = true;
  const version = generation;
  try {
    const texts = batch.map(item => item.text);
    // A long paragraph is split only for transport, then rendered as one translation.
    const chunks = length > 6000 ? texts[0].match(/[\s\S]{1,3000}/gu).map(chunk => [chunk]) : [texts];
    const results = [];
    for (const group of chunks) {
      const reply = await chrome.runtime.sendMessage({ type: 'translate', texts: group });
      if (generation !== version) return;
      if (reply.error) throw new Error(reply.error);
      results.push(...reply.translations);
    }
    batch.forEach(({ element, text }, index) => {
      render(element, text, chunks.length > 1 ? results.join('') : results[index]);
    });
  } catch (error) {
    if (generation === version) {
      active = false;
      chrome.runtime.sendMessage({ type: 'failure', message: error.message }).catch(() => {});
    }
  } finally {
    running = false;
    schedule();
  }
}

async function refresh() {
  generation++;
  active = false;
  viewport.disconnect();
  changes.disconnect();
  visible.clear();
  document.querySelectorAll('.reddit-zh-output').forEach(node => node.remove());
  const status = await chrome.runtime.sendMessage({ type: 'status' });
  active = status.active;
  if (active) {
    scan(document.body);
    changes.observe(document.body, { childList: true, subtree: true, characterData: true });
  }
}

document.addEventListener('visibilitychange', schedule);
chrome.runtime.onMessage.addListener(message => {
  if (message.type === 'refresh') refresh();
});
refresh();
