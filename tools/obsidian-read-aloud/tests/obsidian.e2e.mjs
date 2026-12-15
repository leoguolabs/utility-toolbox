import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFile, mkdir, mkdtemp, open, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { chromium } from 'playwright-core';

const id = 'leo-read-aloud';
const note = '朗读验证.md';
const fixture = `---
test: HIDDEN_FRONTMATTER
---

# 朗读验证

## 第一节

这是 **编辑测试**，小鸟从清晨的树林飞到窗前。请把这句话慢慢读完，然后读下一句。

窗外还有很长的一段路。这个句子用于确认暂停以后，可以从同一个地方接着念。

### 子标题

跨过 \`行内代码\` 和 [链接文字](https://example.invalid)。

%%
这句不会被朗读。

## 隐藏标题
%%

## 第一节

第二节独有的句子，[[笔记|别名]]。

第四节
------

后续章节独有的句子。
`;

const appPath = process.env.OBSIDIAN_APP || '/Applications/Obsidian.app';
const root = await mkdtemp(join(tmpdir(), 'obsidian-read-aloud-e2e-'));
const vault = join(root, 'vault');
const profile = join(root, 'profile');
let appProcess;
let browser;
let page;
let log;
let passed = false;

async function waitForPort() {
  for (let attempt = 0; attempt < 120; attempt++) {
    try {
      return (await readFile(join(profile, 'DevToolsActivePort'), 'utf8')).split('\n')[0];
    } catch (error) {
      if (error.code !== 'ENOENT' || appProcess.exitCode !== null) throw error;
      await new Promise(resolve => setTimeout(resolve, 250));
    }
  }
  throw new Error('Obsidian did not open its test connection.');
}

try {
  const pluginDirectory = join(vault, '.obsidian/plugins', id);
  const distribution = new URL('../dist/', import.meta.url);
  const { version } = JSON.parse(await readFile(new URL('../manifest.json', import.meta.url), 'utf8'));
  const architecture = process.arch === 'arm64' ? 'arm64' : 'x86_64';
  const archive = fileURLToPath(new URL(`${id}-${version}-darwin-${architecture}.zip`, distribution));
  await mkdir(profile);
  const installedUpdate = process.env.OBSIDIAN_UPDATE_ASAR;
  if (installedUpdate) await copyFile(installedUpdate, join(profile, basename(installedUpdate)));
  await mkdir(join(vault, '.obsidian/plugins'), { recursive: true });
  await promisify(execFile)('/usr/bin/ditto', ['-x', '-k', archive, join(pluginDirectory, '..')]);
  await writeFile(join(vault, '.obsidian/app.json'), JSON.stringify({ nativeMenus: false }));
  await writeFile(join(vault, note), fixture);
  await writeFile(join(vault, '空笔记.md'), '<!-- EMPTY_NOTE -->\n');
  await writeFile(join(vault, '超限笔记.md'), '读'.repeat(20_001));
  await writeFile(join(vault, '长笔记.md'),
    Array.from({ length: 16 }, (_, index) => `第 ${index + 1} 段。这是用来验证多段朗读缓冲进度的文字。`.repeat(4)).join('\n\n'));
  await writeFile(join(profile, 'obsidian.json'), JSON.stringify({
    vaults: { a812d5f3871bf111: { path: vault, ts: Date.now(), open: true } },
  }));
  log = await open(join(root, 'obsidian.log'), 'w');
  appProcess = spawn(join(appPath, 'Contents/MacOS/Obsidian'), [
    `--user-data-dir=${profile}`, '--remote-debugging-address=127.0.0.1', '--remote-debugging-port=0',
  ], { stdio: ['ignore', log.fd, log.fd] });
  const port = await waitForPort();
  browser = await chromium.connectOverCDP('http://127.0.0.1:' + port);
  page = browser.contexts()[0].pages().find(page => page.url().startsWith('app://obsidian.md/'));
  assert(page, 'Obsidian window not found');
  page.setDefaultTimeout(10_000);
  await page.bringToFront();
  page.on('pageerror', error => console.error('Obsidian error:', error.message));
  page.on('console', message => {
    if (['warning', 'error'].includes(message.type())) console.error('Obsidian:', message.text());
  });
  await page.waitForFunction(() => window.app?.workspace?.layoutReady);
  const appTitle = await page.title();
  assert.match(appTitle, /Obsidian/);
  await page.getByRole('button', { name: 'Trust author and enable plugins' }).click();
  await page.waitForFunction(() => activeWindow.document.title.startsWith('Settings'));
  await page.evaluate(() => app.setting.close());
  await page.bringToFront();
  await page.waitForFunction(() => activeWindow === window);
  await page.evaluate(async ({ id, note }) => {
    await app.plugins.loadManifests();
    await app.plugins.enablePluginAndSave(id);
    const plugin = app.plugins.getPlugin(id);
    if (!plugin?.playback) throw new Error('Plugin did not load');

    // Capture the input and status of the real worker without recording credentials.
    window.readAloudTest = { runs: [], controls: [], closed: [] };
    const start = plugin.playback.start.bind(plugin.playback);
    const send = plugin.playback.send.bind(plugin.playback);
    plugin.playback.start = (text, key, options) => {
      start(text, key, options);
      const child = plugin.playback.child;
      readAloudTest.runs.push({ text, options });
      child.on('close', () => readAloudTest.closed.push(child.pid));
    };
    plugin.playback.send = message => {
      if ('paused' in message || ('playbackSpeed' in message && !('key' in message))) {
        readAloudTest.controls.push(message);
      }
      send(message);
    };
    const leaf = app.workspace.getLeaf();
    await leaf.openFile(app.vault.getFileByPath(note), { active: true });
    await leaf.setViewState({ type: 'markdown', state: { file: note, mode: 'source', source: true } });
  }, { id, note });

  const status = page.locator('.leo-read-status');
  const noteButton = page.locator('.workspace-leaf.mod-active .leo-read-note');
  const progress = status.getByRole('progressbar');
  const waitForRun = async number => {
    await page.waitForFunction(count => readAloudTest.runs.length >= count, number);
    return page.evaluate(count => readAloudTest.runs[count - 1], number);
  };
  const waitForPhase = (phase, timeout = 25_000) => page.waitForFunction(
    phase => document.querySelector('.leo-read-status')?.dataset.phase === phase, phase, { timeout });
  const waitForExit = number => page.waitForFunction(count => readAloudTest.closed.length >= count, number);
  const stop = () => status.getByRole('button', { name: '停止朗读' }).click();
  const command = suffix => page.evaluate(id => app.commands.executeCommandById(id), id + ':' + suffix);
  const settings = page.locator('.modal').filter({ hasText: 'OpenAI 朗读设置' });

  await page.evaluate(() => {
    const editor = app.workspace.getLeaf().view.editor;
    editor.setSelection({ line: 8, ch: 0 }, { line: 10, ch: editor.getLine(10).length });
  });
  await noteButton.click();
  const selection = await waitForRun(1);
  assert.match(selection.text, /这是 编辑测试/);
  assert.doesNotMatch(selection.text, /子标题|\*\*/);
  assert.equal(selection.options.voice, 'cedar');
  await status.getByRole('button', { name: '暂停朗读' }).click();
  await waitForPhase('paused');
  await status.getByRole('button', { name: '继续朗读' }).click();
  await waitForPhase('playing');
  await page.waitForFunction(() => Number(document.querySelector('.leo-read-progress')?.getAttribute('aria-valuenow')) > 1);
  await status.getByRole('button', { name: '暂停朗读' }).click();
  await waitForPhase('paused');
  const pausedAt = await progress.getAttribute('aria-valuenow');
  await new Promise(resolve => setTimeout(resolve, 800));
  assert.equal(await progress.getAttribute('aria-valuenow'), pausedAt);
  await command('settings');
  await settings.getByRole('combobox').selectOption('marin');
  await settings.locator('input[type=range]').first().press('ArrowRight');
  await settings.locator('input[type=range]').nth(1).press('End');
  await page.keyboard.press('Escape');
  assert(await page.evaluate(() => readAloudTest.controls.some(item => item.playbackSpeed === 2)));
  await status.getByRole('button', { name: '继续朗读' }).click();
  await waitForPhase('completed');
  assert.equal(await progress.getAttribute('aria-valuenow'), '100');
  await waitForExit(1);
  console.log('PASS Obsidian 源码选区 → OpenAI Realtime → Mac 播放 · 合成期暂停、播放期暂停、继续、即时变速和完成');

  await page.evaluate(() => app.workspace.getLeaf().view.editor.setCursor({ line: 10, ch: 0 }));
  await page.locator('.cm-content .cm-line').filter({ hasText: '窗外还有' }).click({ button: 'right' });
  const wholeItem = page.locator('.menu').getByText('朗读全文', { exact: true });
  await wholeItem.click();
  const whole = await waitForRun(2);
  assert.match(whole.text, /朗读验证.*第一节.*子标题.*行内代码.*链接文字.*第二节独有的句子，别名.*后续章节独有的句子/s);
  assert.doesNotMatch(whole.text, /HIDDEN_FRONTMATTER|隐藏标题|不会被朗读|example\.invalid|\[\[/);
  assert.equal(whole.options.voice, 'marin');
  assert.equal(whole.options.synthesisSpeed, 1.05);
  await stop();
  await waitForExit(2);
  console.log('PASS 源码右键全文 · 清理 Markdown、属性、注释及内部链接 · 新会话应用新设置');

  await page.evaluate(note => app.workspace.getLeaf().setViewState({
    type: 'markdown', state: { file: note, mode: 'preview' },
  }), note);
  const preview = page.locator('.workspace-leaf.mod-active .markdown-preview-view');
  const startPara = preview.locator('p').filter({ hasText: '这是 编辑测试' });
  const endPara = preview.locator('p').filter({ hasText: '窗外还有' });
  await startPara.scrollIntoViewIfNeeded();
  await preview.evaluate(el => {
    const paragraphs = [...el.querySelectorAll('p')];
    const start = paragraphs.find(p => p.textContent.startsWith('这是'));
    const end = paragraphs.find(p => p.textContent.startsWith('窗外'));
    const range = document.createRange();
    range.setStart(start.querySelector('strong').firstChild, 0);
    range.setEnd(end.firstChild, 8);
    const selection = document.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  });
  await startPara.locator('strong').click({ button: 'right' });
  await page.locator('.menu').getByText('阅读', { exact: true }).click();
  const rendered = await waitForRun(3);
  assert.match(rendered.text, /^编辑测试.*窗外还有很长的一/s);
  assert.doesNotMatch(rendered.text, /朗读本节|这是|同一个地方/);
  assert(await endPara.isVisible());

  const chapters = preview.getByRole('button', { name: '朗读本节 · 第一节', exact: true });
  assert.equal(await chapters.count(), 2);
  await chapters.nth(1).click();
  const second = await waitForRun(4);
  assert.match(second.text, /^第一节\s+第二节独有的句子，别名。$/);
  await waitForExit(3);
  await chapters.first().focus();
  await page.keyboard.press('Enter');
  const first = await waitForRun(5);
  assert.match(first.text, /^第一节.*子标题.*行内代码.*链接文字/s);
  assert.doesNotMatch(first.text, /第二节独有的句子|隐藏标题|第四节|朗读本节/);
  await waitForExit(4);
  await waitForPhase('playing');
  if (process.env.LEO_READ_ALOUD_EVIDENCE) {
    await chapters.first().hover();
    await page.screenshot({ path: process.env.LEO_READ_ALOUD_EVIDENCE });
  }
  await command('stop');
  await waitForExit(5);
  console.log('PASS 阅读视图跨段右键选区 · 同名章节和 Setext 边界 · Tab/Enter 按钮 · 切段停止旧进程');

  await page.evaluate(() => app.workspace.getLeaf().openFile(app.vault.getFileByPath('空笔记.md')));
  await command('read-document');
  await page.getByText('这段内容没有可朗读的文字。', { exact: true }).waitFor();
  await page.evaluate(() => app.workspace.getLeaf().openFile(app.vault.getFileByPath('超限笔记.md')));
  await command('read-document');
  await page.locator('.notice').filter({ hasText: '一次最多朗读 20,000 个字符。' }).waitFor();
  assert.equal(await page.evaluate(() => readAloudTest.runs.length), 5);
  await page.evaluate(() => app.workspace.getLeaf().openFile(app.vault.getFileByPath('长笔记.md')));
  await command('read-document');
  await waitForRun(6);
  await waitForPhase('playing');
  await page.waitForFunction(() =>
    /已缓冲 [1-9]\d*%.*第 \d+\/[2-9]\d* 段/.test(document.querySelector('.leo-read-progress')?.getAttribute('aria-valuetext')));
  await page.evaluate(id => app.plugins.disablePluginAndSave(id), id);
  await waitForExit(6);
  await noteButton.waitFor({ state: 'detached' });
  await status.waitFor({ state: 'detached' });
  await page.evaluate(id => app.plugins.enablePluginAndSave(id), id);
  assert.deepEqual(await page.evaluate(id => app.plugins.getPlugin(id).settings, id),
    { voice: 'marin', synthesisSpeed: 1.05, playbackSpeed: 2 });
  console.log('PASS 空白与超限保护 · 长笔记分段和缓冲 · 禁用插件停止播放器 · 重新启用后设置保留');

  await command('set-key');
  const keyInput = page.getByRole('textbox', { name: 'OpenAI API Key' }).or(page.locator('input[type=password][aria-label="OpenAI API Key"]'));
  await keyInput.fill('sk-invalid-e2e-placeholder');
  await page.getByRole('button', { name: '保存', exact: true }).click();
  assert(await page.evaluate(() =>
    app.secretStorage.getSecret('leo-read-aloud-openai-api-key') === 'sk-invalid-e2e-placeholder'));
  assert.doesNotMatch(await readFile(join(pluginDirectory, 'data.json'), 'utf8'), /sk-invalid/);
  console.log('PASS 密码输入与 Obsidian 本机密钥存储');
  console.log('E2E PASS · ' + appTitle);
  passed = true;
} finally {
  if (!passed && page) await page.screenshot({ path: join(root, 'failure.png'), timeout: 3000 }).catch(() => {});
  await browser?.close();
  if (appProcess?.pid && appProcess.exitCode === null && appProcess.signalCode === null) {
    appProcess.kill();
    await once(appProcess, 'exit');
  }
  await log?.close();
  if (passed) await rm(root, { recursive: true });
  else console.error('保留失败现场 ' + root);
}
