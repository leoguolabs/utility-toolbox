const { Modal, Notice, PluginSettingTab, Setting } = require('obsidian');

const voices = ['cedar', 'marin', 'alloy', 'ash', 'ballad', 'coral', 'echo', 'sage', 'shimmer', 'verse'];
const secretId = 'leo-read-aloud-openai-api-key';
const defaults = { voice: 'cedar', synthesisSpeed: 1, playbackSpeed: 1 };

function loadSettings(data) {
  const settings = { ...defaults };
  if (voices.includes(data?.voice)) settings.voice = data.voice;
  for (const [field, min, max] of [['synthesisSpeed', 0.25, 1.5], ['playbackSpeed', 0.5, 2]]) {
    const value = data?.[field];
    if (typeof value === 'number' && value >= min && value <= max) settings[field] = value;
  }
  return settings;
}

class KeyModal extends Modal {
  constructor(app, resolve) {
    super(app);
    this.resolve = resolve;
  }

  onOpen() {
    this.setTitle('设置 OpenAI API Key');
    const form = this.contentEl.createEl('form');
    new Setting(form)
      .setName('OpenAI API Key')
      .setDesc('使用具备 Realtime 权限的密钥。Obsidian 会把密钥保存在本机的密钥存储中。')
      .addText(input => {
        this.input = input.inputEl;
        this.input.type = 'password';
        this.input.autocomplete = 'off';
        this.input.required = true;
        this.input.setAttribute('aria-label', 'OpenAI API Key');
      });
    form.createEl('button', { text: '保存', cls: 'mod-cta', type: 'submit' });
    form.addEventListener('submit', event => {
      event.preventDefault();
      const key = this.input.value.trim();
      if (!/^[!-~]+$/.test(key)) {
        new Notice('请输入有效的 API Key。');
        return;
      }
      this.app.secretStorage.setSecret(secretId, key);
      this.key = key;
      this.close();
    });
    this.input.focus();
  }

  onClose() {
    this.resolve(this.key);
    this.key = undefined;
    this.contentEl.empty();
  }
}

function renderSettings(container, plugin) {
  container.empty();
  new Setting(container).setName('OpenAI API Key')
    .setDesc('也可以使用环境变量 OPENAI_API_KEY 或现有 WPS 朗读的 macOS 钥匙串密钥。朗读内容会发送给 OpenAI。')
    .addButton(button => button.setButtonText('设置密钥').onClick(() => plugin.promptKey()));
  new Setting(container).setName('音色').setDesc('下次朗读时生效。')
    .addDropdown(dropdown => {
      for (const voice of voices) dropdown.addOption(voice, voice);
      dropdown.setValue(plugin.settings.voice).onChange(voice => plugin.updateSettings({ voice }));
    });
  new Setting(container).setName('合成语速').setDesc('0.25–1.50×，下次朗读时生效。')
    .addSlider(slider => slider.setLimits(0.25, 1.5, 0.05).setValue(plugin.settings.synthesisSpeed)
      .setDynamicTooltip().onChange(synthesisSpeed => plugin.updateSettings({ synthesisSpeed })));
  new Setting(container).setName('播放速度').setDesc('0.50–2.00×，在当前朗读中即时生效。')
    .addSlider(slider => slider.setLimits(0.5, 2, 0.05).setValue(plugin.settings.playbackSpeed)
      .setDynamicTooltip().onChange(playbackSpeed => plugin.updateSettings({ playbackSpeed })));
}

class SettingsTab extends PluginSettingTab {
  constructor(plugin) {
    super(plugin.app, plugin);
    this.plugin = plugin;
  }

  display() {
    renderSettings(this.containerEl, this.plugin);
  }
}

class SettingsModal extends Modal {
  constructor(plugin) {
    super(plugin.app);
    this.plugin = plugin;
  }

  onOpen() {
    this.setTitle('OpenAI 朗读设置');
    renderSettings(this.contentEl, this.plugin);
  }

  onClose() {
    this.contentEl.empty();
  }
}

module.exports = { KeyModal, SettingsModal, SettingsTab, loadSettings, secretId };
