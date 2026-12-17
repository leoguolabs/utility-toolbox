// Keep the controls outside Reddit's editor, form and keyboard handlers.
(() => {
  const host = document.createElement('div');
  host.style.cssText = 'position:fixed;z-index:2147483646;display:none';
  const panel = host.attachShadow({ mode: 'closed' });
  panel.innerHTML = `
    <style>
      :host { color-scheme: light dark; }
      div { display:flex; align-items:center; gap:6px; font:13px/1.4 system-ui; }
      button,span { border-radius:16px; padding:5px 11px; background:Canvas; color:CanvasText;
        border:1px solid #8886; font:inherit; }
      button { cursor:pointer; }
      button:disabled { opacity:.75; cursor:wait; }
      button:last-child { background:#00685e; color:white; border-color:transparent; }
      button:hover { filter:brightness(1.12); }
      span:empty { display:none; }
      span { max-width: min(210px,40vw); }
      textarea { box-sizing:border-box; width:100%; height:90px; font:14px/1.45 system-ui; }
    </style>
    <div>
      <span role="status"></span>
      <button type="button" hidden>恢复原文</button>
      <button type="button" title="将当前草稿发给 OpenAI Terra 翻译，仅填回输入框">译成英文</button>
    </div>
    <textarea readonly hidden aria-label="英文译文，可手动复制"></textarea>`;
  const [undo, translate] = panel.querySelectorAll('button');
  const message = panel.querySelector('span');
  const fallback = panel.querySelector('textarea');
  const history = new WeakMap();
  let editor;
  let revision = 0;
  let pending;

  function read(field) {
    return field instanceof HTMLTextAreaElement ? field.value : field.innerText;
  }

  function position() {
    if (!editor?.isConnected) {
      host.style.display = 'none';
      return;
    }
    const rect = editor.getBoundingClientRect();
    const visible = rect.width && rect.height && rect.bottom > 0 && rect.top < innerHeight;
    host.style.display = visible ? 'block' : 'none';
    if (!visible) return;
    host.style.left = Math.max(6, Math.min(rect.right, innerWidth - 6) - host.offsetWidth) + 'px';
    const above = rect.top - host.offsetHeight - 6;
    host.style.top = (above >= 6 ? above : Math.min(rect.bottom + 6, innerHeight - host.offsetHeight - 6)) + 'px';
  }

  function reset() {
    revision++;
    pending = null;
    translate.disabled = false;
    translate.textContent = '译成英文';
    message.textContent = '';
    fallback.hidden = true;
    fallback.value = '';
    undo.hidden = !editor || history.get(editor)?.english !== read(editor);
    position();
  }

  const resize = new ResizeObserver(position);
  resize.observe(host);
  window.addEventListener('scroll', position, true);
  window.addEventListener('resize', position);

  document.addEventListener('focusin', event => {
    if (event.target === host) return;
    const path = event.composedPath().filter(node => node instanceof Element);
    const field = path.find(node => node.matches('textarea,[contenteditable="true"],[contenteditable="plaintext-only"]'));
    const comment = path.some(node => node.matches(
      'shreddit-composer,shreddit-comment-composer,comment-composer-host,shreddit-comment,.commentarea,.usertext-edit,[slot="comment-composer"]'
    ));
    const thread = location.pathname.includes('/comments/') &&
      path.some(node => node.matches('reddit-rte,shreddit-composer,textarea[name="text"],[data-lexical-editor="true"],.ProseMirror'));
    const excluded = path.some(node => node.matches('chat-app,shreddit-chat,header,[role="search"],[role="dialog"]'));
    const next = field && !excluded && (comment || thread) ? field : null;
    if (editor === next) return;
    if (editor) resize.unobserve(editor);
    editor = next;
    if (editor) {
      if (!host.isConnected) document.body.append(host);
      resize.observe(editor);
    }
    reset();
  }, true);

  document.addEventListener('input', event => {
    if (!editor || !event.composedPath().includes(editor)) return;
    history.delete(editor);
    if (translate.disabled) {
      revision++;
      undo.hidden = true;
    } else {
      reset();
    }
  }, true);

  for (const button of [translate, undo]) {
    button.addEventListener('mousedown', event => event.preventDefault());
  }

  function replace(field, text) {
    field.focus({ preventScroll: true });
    if (field instanceof HTMLTextAreaElement) {
      field.select();
    } else {
      const range = document.createRange();
      range.selectNodeContents(field);
      const selection = field.getRootNode().getSelection?.() || window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      if (!selection.anchorNode || !field.contains(selection.anchorNode)) return false;
    }
    // Use Chrome's editing pipeline so Reddit receives input and native undo works.
    document.execCommand('insertText', false, text);
    return read(field).replace(/\s+/g, ' ').trim() === text.replace(/\s+/g, ' ').trim();
  }

  function offerCopy(text) {
    message.textContent = '请手动复制下方文字';
    fallback.value = text;
    fallback.hidden = false;
  }

  translate.onclick = async event => {
    if (!event.isTrusted || !editor || translate.disabled) return;
    const field = editor;
    const original = read(field);
    reset();
    if (!original.trim()) {
      message.textContent = '请先输入评论';
      return;
    }
    const version = revision;
    pending = version;
    const url = location.href;
    translate.disabled = true;
    translate.textContent = '翻译中…';
    try {
      const reply = await chrome.runtime.sendMessage({ type: 'draft', text: original });
      if (pending !== version || field !== editor || !field.isConnected || url !== location.href) return;
      if (revision !== version || read(field) !== original) {
        message.textContent = '草稿已修改，请重新翻译';
        return;
      }
      if (reply.error) throw new Error(reply.error);
      if (field.querySelector('img,video,a,pre,code,blockquote,ul,ol,strong,em,[contenteditable="false"]') ||
          !replace(field, reply.english)) {
        offerCopy(reply.english);
        return;
      }
      history.set(field, { original, english: read(field) });
      undo.hidden = false;
    } catch (error) {
      if (pending === version) message.textContent = error.message;
    } finally {
      if (pending === version) {
        pending = null;
        translate.disabled = false;
        translate.textContent = '译成英文';
        position();
      }
    }
  };

  undo.onclick = event => {
    if (!event.isTrusted || !editor || translate.disabled) return;
    const saved = history.get(editor);
    if (!saved || saved.english !== read(editor)) return;
    if (!replace(editor, saved.original)) offerCopy(saved.original);
    history.delete(editor);
    undo.hidden = true;
  };
})();
