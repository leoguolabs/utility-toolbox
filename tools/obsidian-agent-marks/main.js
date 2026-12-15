const { Plugin, MarkdownView, Modal, Notice, setIcon } = require("obsidian");
const { clipboard } = require("electron");

function position(point) {
  return `L${point.line + 1}:C${point.ch + 1}`;
}

function location(mark) {
  if (mark.scope) return `${mark.path} · ${mark.scope}（阅读选文）`;
  return `${mark.path} · ${position(mark.from)}–${position(mark.to)}`;
}

function formatMarks(marks) {
  const header = "请按以下批注逐项回答问题或修改文件。路径相对于 Obsidian 仓库根目录，行列从 1 开始，结束位置不包含在内。请先核对原文，若位置与原文不符，请勿盲改。";
  const items = marks.map((mark, index) => {
    const quote = mark.text.split("\n").map(line => "> " + line).join("\n");
    return `### ${index + 1}. ${location(mark)}\n\n原文\n${quote}\n\n批注\n${mark.comment}`;
  });
  return [header, ...items].join("\n\n");
}

function editorMark(editor, file) {
  const text = editor.getSelection();
  if (!file || !text.trim()) return null;
  return { path: file.path, text, from: editor.getCursor("from"), to: editor.getCursor("to") };
}

function pointAt(source, offset) {
  const lines = source.slice(0, offset).split("\n");
  return { line: lines.length - 1, ch: lines.at(-1).length };
}

// Resolve the first and last visible text nodes independently. A DOM range
// skips paragraph breaks and link targets, so its text is not Markdown.
function selectedEdges(range) {
  const root = range.commonAncestorContainer;
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node = root.nodeType === Node.TEXT_NODE ? root : walker.nextNode();
  let first, last;
  while (node) {
    if (range.intersectsNode(node)) {
      const start = node === range.startContainer ? range.startOffset : 0;
      const end = node === range.endContainer ? range.endOffset : node.length;
      const part = node.data.slice(start, end);
      if (part.trim()) {
        first ??= { node, offset: start + part.length - part.trimStart().length };
        last = { node, offset: start + part.trimEnd().length };
      }
    } else if (first) break;
    node = walker.nextNode();
  }
  return { first, last };
}

function readingSection(view, node, sections) {
  const renderer = view.previewMode?.renderer;
  const parent = node.parentElement;
  // Query the current render, including notes already open when enabled.
  const info = renderer?.getSectionInfo?.(parent);
  if (info) {
    return {
      element: renderer.getSectionForElement?.(parent)?.el,
      start: info.lineStart, end: info.lineEnd
    };
  }
  for (let el = parent; el && el !== view.containerEl; el = el.parentElement) {
    const cached = sections.get(el);
    if (cached?.path === view.file.path) return cached;
  }
}

function sourceOffset(edge, section, lines, starts) {
  if (!section || starts[section.start] == null) return null;
  const block = lines.slice(section.start, section.end + 1).join("\n");
  const text = edge.node.data.trim();
  const leading = edge.node.data.length - edge.node.data.trimStart().length;
  let index = block.indexOf(text);
  if (index < 0) return null;
  if (block.indexOf(text, index + 1) >= 0) {
    // Resolve repeated table cells or inline spans by their visible order.
    const el = section.element;
    if (!el?.contains(edge.node)) return null;
    const prefix = el.ownerDocument.createRange();
    prefix.selectNodeContents(el);
    prefix.setEnd(edge.node, 0);
    const count = value => value.split(text).length - 1;
    if (count(el.textContent) !== count(block)) return null;
    const before = count(prefix.toString());
    for (let i = 0; i < before; i++) index = block.indexOf(text, index + text.length);
    if (index < 0) return null;
  }
  return starts[section.start] + index + edge.offset - leading;
}

function previewMark(view, range, sections, visibleText) {
  const text = visibleText.trim() || range.toString().trim();
  if (!text) return null;
  const path = view.file.path;
  const source = view.getViewData().replace(/\r\n?/g, "\n");
  const { first, last } = selectedEdges(range);
  const left = first && readingSection(view, first.node, sections);
  const right = last && readingSection(view, last.node, sections);
  const lines = source.split("\n");
  const starts = [0];
  for (const line of lines) starts.push(starts.at(-1) + line.length + 1);
  let start = sourceOffset(first, left, lines, starts);
  let end = sourceOffset(last, right, lines, starts);
  if (start == null || end == null || end <= start) {
    const lower = starts[left?.start] ?? 0;
    const upper = starts[right?.end + 1] ?? source.length;
    const block = source.slice(lower, upper);
    const index = block.indexOf(text);
    if (index < 0 || block.indexOf(text, index + 1) >= 0) {
      // Generated content may have no verbatim source. Preserve the user's
      // selection without claiming exact columns or blocking annotation.
      const scope = left && right ? `L${left.start + 1}–L${right.end + 1} 所在段落` : "按选文定位";
      return { path, text, scope };
    }
    start = lower + index;
    end = start + text.length;
  }
  return { path, text: source.slice(start, end), from: pointAt(source, start), to: pointAt(source, end) };
}

function readingSelection(view, sections) {
  const selection = view.contentEl.ownerDocument.getSelection();
  if (!selection?.rangeCount || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0).cloneRange();
  if (!view.contentEl.contains(range.commonAncestorContainer)) return null;
  const visibleText = selection.toString();
  return () => previewMark(view, range, sections, visibleText);
}

function button(parent, label, action, cls = "") {
  const element = parent.createEl("button", { text: label, cls });
  element.onclick = action;
  return element;
}

function showQuote(parent, mark) {
  parent.createDiv({ cls: "am-location", text: location(mark) });
  parent.createEl("blockquote", { cls: "am-quote", text: mark.text });
}

class Annotation extends Modal {
  constructor(plugin, mark, refresh) {
    super(plugin.app);
    this.plugin = plugin;
    this.mark = mark;
    this.refresh = refresh;
  }

  onOpen() {
    const { contentEl, mark, plugin } = this;
    this.setTitle(this.refresh ? "编辑批注" : "添加标记");
    showQuote(contentEl, mark);
    const input = contentEl.createEl("textarea", {
      cls: "am-input", placeholder: "想问什么，或希望 AI 怎么改？",
      attr: { "aria-label": "批注", rows: 4 }
    });
    input.value = mark.comment ?? "";
    const actions = contentEl.createDiv({ cls: "am-actions" });
    const submit = (copy) => {
      if (!input.value.trim()) return input.focus();
      mark.comment = input.value.trim();
      if (!this.refresh) plugin.marks.push(mark);
      plugin.changed();
      this.close();
      this.refresh?.();
      if (copy) plugin.copy();
      else new Notice(`已保存 · 共 ${plugin.marks.length} 条标记`);
    };
    button(actions, "取消", () => this.close());
    button(actions, "保存", () => submit(false));
    button(actions, "保存并复制全部", () => submit(true), "mod-cta");
    input.onkeydown = event => {
      if (event.key === "Enter" && (event.metaKey || event.ctrlKey) && !event.isComposing) {
        event.preventDefault();
        submit(true);
      }
    };
    input.focus();
  }
}

class Collection extends Modal {
  constructor(plugin) {
    super(plugin.app);
    this.plugin = plugin;
  }

  onOpen() {
    const { contentEl, plugin } = this;
    contentEl.empty();
    this.setTitle(`AI 标记 · ${plugin.marks.length}`);
    if (!plugin.marks.length) {
      contentEl.createEl("p", { text: "在笔记中选中文字，点击「标记」添加批注。" });
      return;
    }
    const list = contentEl.createDiv({ cls: "am-list" });
    for (const mark of plugin.marks) {
      const row = list.createDiv({ cls: "am-row" });
      showQuote(row, mark);
      row.createDiv({ cls: "am-comment", text: mark.comment });
      const actions = row.createDiv({ cls: "am-actions" });
      button(actions, "编辑", () => new Annotation(plugin, mark, () => this.onOpen()).open());
      button(actions, "移除", () => {
        plugin.marks = plugin.marks.filter(item => item !== mark);
        plugin.changed();
        this.onOpen();
      });
    }
    const actions = contentEl.createDiv({ cls: "am-actions" });
    const clear = button(actions, "清空", () => {
      clear.setText("确认清空全部");
      clear.addClass("mod-warning");
      clear.onclick = () => {
        plugin.marks = [];
        plugin.changed();
        this.close();
      };
    });
    button(actions, "复制全部", () => plugin.copy(), "mod-cta");
  }
}

module.exports = class AgentMarks extends Plugin {
  async onload() {
    this.marks = (await this.loadData())?.marks ?? [];
    this.pending = Promise.resolve();
    this.sections = new WeakMap();
    this.registerMarkdownPostProcessor((element, context) => {
      const info = context.getSectionInfo(element);
      if (info) this.sections.set(element, {
        element, path: context.sourcePath, start: info.lineStart, end: info.lineEnd
      });
    });
    const review = () => new Collection(this).open();
    this.addRibbonIcon("message-square-quote", "查看 AI 标记", review);
    this.status = this.addStatusBarItem();
    this.status.addClass("mod-clickable");
    this.status.onclick = review;
    this.updateStatus();
    this.addCommand({ id: "review", name: "查看 AI 标记", callback: review });
    this.addCommand({ id: "copy", name: "复制全部标记", callback: () => this.copy() });
    // The command palette moves focus to its search field, which clears
    // Chromium's reading selection before it asks which commands are available.
    let savedSelection;
    this.registerDomEvent(document, "selectionchange", () => {
      const view = this.app.workspace.getActiveViewOfType(MarkdownView);
      if (view?.getMode() !== "preview") {
        savedSelection = null;
        return;
      }
      const capture = readingSelection(view, this.sections);
      if (capture) savedSelection = { view, file: view.file, capture };
      else if (!document.querySelector(".prompt")) savedSelection = null;
    });
    this.registerEvent(this.app.workspace.on("active-leaf-change", () => {
      savedSelection = null;
    }));
    this.addCommand({
      id: "add", name: "标记选中文字",
      checkCallback: checking => {
        const view = this.app.workspace.getActiveViewOfType(MarkdownView);
        if (!view?.file) return false;
        if (view.getMode() === "preview") {
          let capture = readingSelection(view, this.sections);
          if (!capture && savedSelection?.view === view && savedSelection.file === view.file) {
            capture = savedSelection.capture;
          }
          if (capture && !checking) this.annotate(capture());
          return !!capture;
        }
        const mark = editorMark(view.editor, view.file);
        if (!checking && mark) this.annotate(mark);
        return !!mark;
      }
    });
    this.registerEvent(this.app.workspace.on("editor-menu", (menu, editor, view) => {
      const mark = editorMark(editor, view?.file);
      if (mark) menu.addItem(item => item.setTitle("添加 AI 标记")
        .setIcon("message-square-plus").onClick(() => this.annotate(mark)));
    }));
    this.registerEvent(this.app.vault.on("rename", (file, oldPath) => {
      let changed = false;
      for (const mark of this.marks) {
        if (mark.path === oldPath || mark.path.startsWith(oldPath + "/")) {
          mark.path = file.path + mark.path.slice(oldPath.length);
          changed = true;
        }
      }
      if (changed) this.changed();
    }));
    const hide = () => this.bubble?.remove();
    this.register(hide);
    this.registerDomEvent(document, "mousedown", event => {
      if (!event.target.closest(".prompt")) savedSelection = null;
      if (!this.bubble?.contains(event.target)) hide();
    }, true);
    this.registerDomEvent(document, "scroll", hide, true);
    this.registerDomEvent(document, "keydown", hide, true);
    this.registerDomEvent(document, "mouseup", event => {
      if (event.button !== 0 || this.bubble?.contains(event.target)) return;
      const view = this.app.workspace.getActiveViewOfType(MarkdownView);
      if (!view?.file || !view.contentEl.contains(event.target)) return;
      const preview = view.getMode() === "preview";
      let capture;
      if (preview) {
        capture = readingSelection(view, this.sections);
        if (!capture) return;
      } else {
        const mark = editorMark(view.editor, view.file);
        if (!mark) return;
        capture = () => mark;
      }
      hide();
      const bubble = this.bubble = button(document.body, "", () => {
        hide();
        this.annotate(capture());
      }, "am-bubble");
      bubble.onmousedown = e => e.preventDefault();
      setIcon(bubble.createSpan(), "message-square-plus");
      bubble.createSpan({ text: "标记" });
      const left = Math.min(event.clientX - 36, window.innerWidth - bubble.offsetWidth - 8);
      bubble.style.left = Math.max(8, left) + "px";
      bubble.style.top = (event.clientY > 70 ? event.clientY - 58 : event.clientY + 22) + "px";
    });
  }

  annotate(mark) {
    this.bubble?.remove();
    if (mark) new Annotation(this, mark).open();
    else new Notice("请先选中要标记的文字。");
  }

  updateStatus() {
    this.status.setText(`AI 标记 · ${this.marks.length}`);
  }

  changed() {
    this.updateStatus();
    this.pending = this.pending.then(() => this.saveData({ marks: this.marks }))
      .catch(() => new Notice("标记未能写入磁盘，请先复制全部。"));
  }

  copy() {
    if (!this.marks.length) return new Notice("还没有标记");
    try {
      clipboard.writeText(formatMarks(this.marks));
      new Notice(`已复制 ${this.marks.length} 条标记，可粘贴给 AI Agent`);
    } catch {
      new Notice("剪贴板写入失败，请重试");
    }
  }
};
