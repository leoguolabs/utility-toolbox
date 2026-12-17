const selector = [
  'shreddit-post [slot="title"]', 'shreddit-post [slot="text-body"]:not(.reddit-zh-output)',
  'shreddit-comment [slot="comment"]',
  '[data-testid="post-title"]', 'a[data-testid="post-title-text"]',
  '.thing a.title', '.thing .usertext-body .md'
].join(',');
const visible = new Set();
const completed = new WeakMap();
const nearby = new Set();
const pending = new Set();
let prepared = new WeakMap();
let active = false;
let lookahead;
let visibleBusy = false;
let preloadBusy = false;
let visibleTimer;
let preloadTimer;
let preloadEnabled = true;
let generation = 0;

function source(element) {
  const copy = element.cloneNode(true);
  copy.querySelectorAll('.reddit-zh-output,script,style').forEach(node => node.remove());
  if (element.matches('[slot="text-body"], [slot="comment"], .md')) {
    // Reddit renders multiple <p> nodes inline in a single feed preview.
    copy.querySelectorAll('pre,button,form,[hidden],[contenteditable],shreddit-comment').forEach(node => node.remove());
    for (const node of copy.querySelectorAll('p,li,br,blockquote,h1,h2,h3,h4,h5,h6')) {
      node.after('\n');
    }
    const lines = copy.textContent.split(/\n+/).map(line => line.trim()).filter(Boolean);
    return lines.join(element.querySelector('.feed-card-text-preview') ? ' ' : '\n');
  }
  return copy.textContent.trim();
}

function schedule() {
  if (!active || document.hidden) return;
  if (!visibleBusy && !visibleTimer) visibleTimer = setTimeout(() => run(false), 100);
  if (!preloadTimer) schedulePreload();
}

const viewport = new IntersectionObserver(entries => {
  for (const entry of entries) {
    const element = entry.target;
    if (!entry.isIntersecting) {
      visible.delete(element);
      continue;
    }
    visible.add(element);
    // Reveal cached work immediately, even during a slow foreground request.
    const ready = prepared.get(element);
    if (active && ready && canTranslate(element)) {
      render(element, ready.text, ready.translation);
      prepared.delete(element);
    }
  }
  schedule();
});

function observeAhead() {
  lookahead?.disconnect();
  lookahead = null;
  nearby.clear();
  if (!active || !preloadEnabled) return;
  // IntersectionObserver percentages use the root width. Use pixels for one screen below.
  lookahead = new IntersectionObserver((entries, observer) => {
    if (observer !== lookahead) return;
    for (const entry of entries) {
      if (entry.isIntersecting) nearby.add(entry.target);
      else nearby.delete(entry.target);
    }
    schedule();
  }, { rootMargin: '0px 0px ' + window.innerHeight + 'px 0px' });
}

function scan(root) {
  if (!(root instanceof Element)) return;
  const targets = [...root.querySelectorAll(selector)];
  if (root.matches(selector)) targets.push(root);
  for (const element of targets) {
    if (element.parentElement?.closest(selector)) continue;
    viewport.observe(element);
    lookahead?.observe(element);
  }
}

const changes = new MutationObserver(records => {
  for (const record of records) {
    for (const node of record.removedNodes) {
      if (node instanceof Element) completed.get(node)?.output.remove();
    }
    for (const node of record.addedNodes) scan(node);
  }
  schedule();
});

function render(element, text, translation) {
  if (!element.isConnected || source(element) !== text) return;
  const output = document.createElement('span');
  output.className = 'reddit-zh-output';
  output.lang = 'zh-CN';
  output.style.cssText = 'margin:0.32em 0;line-height:1.6;border-inline-start:2px solid #18a58d;padding-inline-start:.65em;overflow-wrap:anywhere';
  // Feed styles can force descendants inline, including the translation.
  output.style.setProperty('display', 'block', 'important');
  output.style.setProperty('white-space', 'pre-line', 'important');
  const preview = element.querySelector('.feed-card-text-preview');
  output.textContent = preview ? translation.trim().replace(/\s*\n+\s*/g, ' ') : translation.trim();
  if (element.matches('shreddit-post > [slot="text-body"]')) {
    // The inner preview clamps its lines. Give the translation its own
    // assignment to the post's outer slot, outside the clamped link.
    output.slot = 'text-body';
    element.after(output);
  } else {
    element.append(output);
  }
  completed.set(element, { text, output });
}

function canTranslate(element) {
  return element.isConnected && !pending.has(element) && element.checkVisibility() &&
    !element.closest('form,pre,code,[contenteditable],shreddit-ad-post,[hidden]') &&
    !element.querySelector('shreddit-spoiler, .md-spoiler-text');
}

function upcoming() {
  const items = [];
  for (const element of nearby) {
    if (!element.isConnected || visible.has(element)) continue;
    const { top } = element.getBoundingClientRect();
    if (top >= innerHeight && top < innerHeight * 2) items.push({ element, top });
  }
  // Count already prepared items too, so a stationary page cannot drain the queue.
  return items.sort((a, b) => a.top - b.top).slice(0, 5).map(item => item.element);
}

async function run(preload) {
  if (preload) preloadTimer = null;
  else visibleTimer = null;
  if (!active || document.hidden || (preload && !preloadEnabled)) return;
  const batch = [];
  let length = 0;
  for (const element of preload ? upcoming() : visible) {
    if (!canTranslate(element)) continue;
    const text = source(element);
    const previous = completed.get(element);
    if (previous?.output.isConnected && previous.text === text) continue;
    previous?.output.remove();
    if (preload && prepared.get(element)?.text === text) continue;
    if (!/\p{L}/u.test(text) || /^https?:\/\/\S+$/.test(text)) continue;
    const han = text.match(/\p{Script=Han}/gu)?.length || 0;
    if (han && han * 3 >= text.match(/\p{L}/gu).length && !/[ぁ-ヿ]/.test(text)) continue;
    if (preload) {
      if (text.length > 2000) continue;
      if (length + text.length > 2000) break;
    } else if (batch.length && length + text.length > 6000) break;
    batch.push({ element, text });
    length += text.length;
    if (batch.length === 10 || length >= 6000) break;
  }
  if (!batch.length) return;
  // A speculative request must never block a new foreground batch.
  if (preload) preloadBusy = true;
  else visibleBusy = true;
  for (const { element } of batch) pending.add(element);
  const version = generation;
  try {
    const texts = batch.map(item => item.text);
    // A long paragraph is split only for transport, then rendered as one translation.
    const chunks = length > 6000 ? texts[0].match(/[\s\S]{1,3000}/gu).map(chunk => [chunk]) : [texts];
    const results = [];
    for (const group of chunks) {
      if (document.hidden) return;
      const reply = await chrome.runtime.sendMessage({ type: 'translate', texts: group, preload });
      if (generation !== version || !active) return;
      if (reply.error) throw new Error(reply.error);
      results.push(...reply.translations);
    }
    batch.forEach(({ element, text }, index) => {
      const translation = chunks.length > 1 ? results.join('') : results[index];
      if (visible.has(element)) render(element, text, translation);
      else if (element.isConnected) prepared.set(element, { text, translation });
    });
  } catch (error) {
    if (generation !== version || !active) return;
    if (preload) {
      // Fall back to visible-only translation until the page is refreshed.
      preloadEnabled = false;
      observeAhead();
    } else {
      active = false;
      chrome.runtime.sendMessage({ type: 'failure', message: error.message }).catch(() => {});
    }
  } finally {
    for (const { element } of batch) pending.delete(element);
    if (preload) preloadBusy = false;
    else visibleBusy = false;
    schedule();
  }
}

async function refresh() {
  const version = ++generation;
  active = false;
  viewport.disconnect();
  observeAhead();
  changes.disconnect();
  visible.clear();
  prepared = new WeakMap();
  document.querySelectorAll('.reddit-zh-output').forEach(node => node.remove());
  const status = await chrome.runtime.sendMessage({ type: 'status' });
  if (version !== generation) return;
  active = status.active;
  preloadEnabled = status.preload !== false;
  observeAhead();
  if (active) {
    scan(document.body);
    changes.observe(document.body, { childList: true, subtree: true, characterData: true });
  }
}

let resizeTimer;
window.addEventListener('resize', () => {
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => {
    if (active && preloadEnabled) {
      observeAhead();
      scan(document.body);
    }
  }, 200);
});
function schedulePreload() {
  clearTimeout(preloadTimer);
  preloadTimer = null;
  if (active && preloadEnabled && !preloadBusy && !document.hidden) {
    preloadTimer = setTimeout(() => run(true), 450);
  }
}
window.addEventListener('scroll', schedulePreload, { passive: true });
document.addEventListener('visibilitychange', schedule);
chrome.runtime.onMessage.addListener(message => {
  if (message.type === 'refresh') refresh();
  if (message.type === 'preload') {
    preloadEnabled = message.enabled;
    observeAhead();
    if (active && preloadEnabled) scan(document.body);
  }
});
refresh();
