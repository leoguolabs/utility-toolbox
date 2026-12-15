const { execFile } = require('node:child_process');
const { userInfo } = require('node:os');
const { join } = require('node:path');
const { promisify } = require('node:util');
const { FileSystemAdapter, MarkdownRenderChild, MarkdownView, Menu, Notice, Plugin } = require('obsidian');
const { chapterHeadings, chapterText, markdownText, previewSelection, sourceSelection } = require('./reading-text');
const { Playback } = require('./playback');
const { KeyModal, SettingsModal, SettingsTab, loadSettings, secretId } = require('./settings');

const runFile = promisify(execFile);
const readLabel = '朗读选区或全文';

module.exports = class ReadAloudPlugin extends Plugin {
  async onload() {
    const adapter = this.app.vault.adapter;
    if (process.platform !== 'darwin' || !(adapter instanceof FileSystemAdapter)) {
      new Notice('OpenAI 文档朗读需要 macOS 桌面版 Obsidian。');
      return;
    }

    this.views = new Map();
    this.chapterButtons = new Set();
    this.request = 0;
    this.settings = loadSettings(await this.loadData());
    this.savedSettings = Promise.resolve();
    this.directory = join(adapter.getBasePath(), this.manifest.dir);
    this.playback = new Playback(this.addStatusBarItem(), this.directory, () => this.stop());
    this.addSettingTab(new SettingsTab(this));
    this.addCommand({ id: 'settings', name: '朗读设置', callback: () => {
      this.settingsModal = new SettingsModal(this);
      this.settingsModal.open();
    } });
    this.addCommand({ id: 'set-key', name: '设置 OpenAI API Key', callback: () => this.promptKey() });

    for (const [mode, name] of [['auto', readLabel], ['selection', '朗读选区'], ['document', '朗读全文']]) {
      this.addCommand({ id: 'read-' + mode, name, checkCallback: checking => {
        const view = this.app.workspace.getActiveViewOfType(MarkdownView);
        if (!view?.file) return false;
        if (!checking) void this.readNote(view, mode);
        return true;
      } });
    }
    for (const [id, name, available, run] of [
      ['pause', '暂停朗读', () => this.playback.child && !this.playback.wantsPause, () => this.playback.setPaused(true)],
      ['resume', '继续朗读', () => this.playback.child && this.playback.wantsPause, () => this.playback.setPaused(false)],
      ['stop', '停止朗读', () => this.playback.child, () => this.stop()],
    ]) {
      this.addCommand({ id, name, checkCallback: checking => {
        if (!available()) return false;
        if (!checking) run();
        return true;
      } });
    }

    const workspace = this.app.workspace;
    this.registerEvent(workspace.on('editor-menu', (menu, editor, info) => {
      if (info.file?.extension !== 'md') return;
      const selection = sourceSelection(editor);
      this.addReadMenuItem(menu, selection ? '朗读选区' : '朗读全文',
        () => markdownText(selection || editor.getValue(), !selection));
    }));
    this.registerEvent(workspace.on('layout-change', () => this.bindViews()));
    this.registerEvent(workspace.on('active-leaf-change', () => this.bindViews()));
    this.registerMarkdownPostProcessor((element, context) => this.addChapterButtons(element, context));
    workspace.onLayoutReady(() => {
      if (this.unloaded) return;
      this.bindViews();
      // Existing reading views may have rendered before the plugin was enabled.
      for (const view of this.views.keys()) if (view.getMode() === 'preview') view.previewMode.rerender(true);
    });
  }

  bindViews() {
    const views = new Set(this.app.workspace.getLeavesOfType('markdown').map(leaf => leaf.view));
    for (const [view, dispose] of this.views) {
      if (views.has(view)) continue;
      dispose();
      this.views.delete(view);
    }
    for (const view of views) {
      if (!(view instanceof MarkdownView) || this.views.has(view)) continue;
      const button = view.addAction('volume-2', readLabel, () => this.readNote(view, 'auto'));
      button.addClass('leo-read-note');
      const preview = view.previewMode.containerEl;
      const contextMenu = event => {
        if (view.getMode() !== 'preview') return;
        const selection = previewSelection(preview);
        if (!selection) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        const menu = new Menu();
        this.addReadMenuItem(menu, '阅读', () => selection);
        menu.showAtMouseEvent(event);
      };
      preview.addEventListener('contextmenu', contextMenu, true);
      this.views.set(view, () => {
        button.remove();
        preview.removeEventListener('contextmenu', contextMenu, true);
      });
    }
  }

  addReadMenuItem(menu, name, getText) {
    menu.addItem(item => item.setTitle(name).setIcon('volume-2').onClick(() => this.read(getText)));
  }

  addChapterButtons(element, context) {
    const headings = [...element.querySelectorAll(chapterHeadings)].filter(heading =>
      !heading.closest('blockquote, pre, code, .markdown-embed, .callout'));
    if (!headings.length) return;
    for (const [index, heading] of headings.entries()) {
      if (heading.querySelector(':scope > .leo-read-chapter')) continue;
      const title = heading.textContent.trim();
      const button = heading.createEl('button', {
        cls: 'leo-read-chapter', type: 'button', text: '朗读本节',
        attr: { 'aria-label': '朗读本节 · ' + title },
      });
      this.chapterButtons.add(button);
      const child = new MarkdownRenderChild(button);
      child.register(() => {
        this.chapterButtons.delete(button);
        button.remove();
      });
      context.addChild(child);
      button.addEventListener('click', event => {
        event.preventDefault();
        event.stopPropagation();
        const view = [...this.views.keys()].find(candidate =>
          candidate.getMode() === 'preview' && candidate.file?.path === context.sourcePath &&
          candidate.previewMode.containerEl.contains(button));
        if (!view || button.closest('.markdown-embed')) return;
        const section = context.getSectionInfo(element);
        if (!section) {
          new Notice('找不到这个章节，请刷新阅读视图后重试。');
          return;
        }
        void this.read(() => chapterText(view.previewMode.get(), section, index));
      });
    }
  }

  readNote(view, mode) {
    return this.read(() => {
      if (!view.file) throw new Error('请先打开要朗读的 Markdown 笔记。');
      const preview = view.getMode() === 'preview';
      if (mode !== 'document') {
        const selection = preview ? previewSelection(view.previewMode.containerEl) : sourceSelection(view.editor);
        if (selection) return preview ? selection : markdownText(selection);
        if (mode === 'selection') throw new Error('请先选中要朗读的文字。');
      }
      return markdownText(preview ? view.previewMode.get() : view.editor.getValue(), true);
    });
  }

  async read(getText) {
    const request = ++this.request;
    try {
      const text = getText();
      if (!text) throw new Error('这段内容没有可朗读的文字。');
      if (text.length > 40000 || [...text].length > 20000) {
        throw new Error('一次最多朗读 20,000 个字符。请选择较短的一段。');
      }
      let key = await this.findKey();
      if (request !== this.request) return;
      if (!key) key = await this.promptKey();
      if (key && request === this.request) this.playback.start(text, key, this.settings);
    } catch (error) {
      if (request === this.request) new Notice(error.message, 8000);
    }
  }

  async findKey() {
    const key = this.app.secretStorage.getSecret(secretId)?.trim() || process.env.OPENAI_API_KEY?.trim();
    if (key) return key;
    const profilePath = join(this.directory, 'build/runtime/personal-film-styles/bytefront-goo/starter/profiles/en-cedar.json');
    const { keychain_service: service } = require(profilePath);
    try {
      const { stdout } = await runFile('/usr/bin/security',
        ['find-generic-password', '-a', userInfo().username, '-s', service, '-w'], { timeout: 10000 });
      return stdout.trim();
    } catch {
      return undefined;
    }
  }

  promptKey() {
    if (this.keyPrompt) return this.keyPrompt;
    this.keyPrompt = new Promise(resolve => {
      this.keyModal = new KeyModal(this.app, resolve);
    }).finally(() => {
      this.keyModal = undefined;
      this.keyPrompt = undefined;
    });
    this.keyModal.open();
    return this.keyPrompt;
  }

  updateSettings(changes) {
    this.settings = { ...this.settings, ...changes };
    if (changes.playbackSpeed !== undefined) this.playback.send({ playbackSpeed: changes.playbackSpeed });
    const settings = this.settings;
    this.savedSettings = this.savedSettings.then(() => this.saveData(settings))
      .catch(() => { if (!this.unloaded) new Notice('无法保存朗读设置。'); });
  }

  stop() {
    ++this.request;
    this.playback?.stop();
  }

  onunload() {
    this.unloaded = true;
    this.stop();
    this.keyModal?.close();
    this.settingsModal?.close();
    for (const dispose of this.views?.values() ?? []) dispose();
    for (const button of this.chapterButtons ?? []) button.remove();
  }
};
