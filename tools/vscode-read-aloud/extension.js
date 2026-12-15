const vscode = require('vscode');
const { spawn, execFile } = require('node:child_process');
const { promisify } = require('node:util');
const { userInfo } = require('node:os');
const { join } = require('node:path');
const { createInterface } = require('node:readline');
const { readableText } = require('./text');

const runFile = promisify(execFile);
const keyName = 'openai.apiKey';
const config = () => vscode.workspace.getConfiguration('leoReadAloud');
const phaseNames = { preparing: '正在合成', buffering: '正在缓冲', playing: '正在朗读',
  paused: '已暂停', stopped: '已停止', completed: '朗读完成', error: '朗读失败' };
const phaseIcons = { preparing: 'loading~spin', buffering: 'loading~spin', playing: 'unmute',
  paused: 'debug-pause', completed: 'check' };
const initialProgress = { phase: 'preparing', progress: 0, buffered: 0, segment: 1, segments: '…' };

function progressDetails(state) {
  return '已播放 ' + state.progress + '% · 已缓冲 ' + state.buffered + '% · 第 '
    + state.segment + '/' + state.segments + ' 段';
}

function statusBarTrack(state) {
  const played = Math.floor(state.progress / 10);
  const buffered = Math.max(played, Math.floor(state.buffered / 10));
  return '█'.repeat(played) + '▒'.repeat(buffered - played) + '░'.repeat(10 - buffered);
}

function createPlaybackNotification(onStop) {
  let latest = initialProgress;
  let reportedPercent = 0;
  let reporter;
  let finish;
  const finished = new Promise(resolve => { finish = resolve; });

  function update(state) {
    latest = state;
    if (!reporter) return;
    // VS Code expects increments. The audio player reports absolute percentages.
    const percent = Math.max(reportedPercent, state.progress);
    reporter.report({ increment: percent - reportedPercent,
      message: phaseNames[state.phase] + ' · ' + progressDetails(state) });
    reportedPercent = percent;
  }

  void vscode.window.withProgress({
    location: vscode.ProgressLocation.Notification, title: 'OpenAI 文档朗读', cancellable: true,
  }, async (progress, token) => {
    reporter = progress;
    const listener = token.onCancellationRequested(onStop);
    try {
      update(latest);
      await finished;
    } finally {
      listener.dispose();
      reporter = undefined;
    }
  });
  return { update, finish };
}

function editorText(editor, mode) {
  if (!editor) throw new Error('请先打开要朗读的文本文档。');
  const ranges = editor.selections.filter(selection => !selection.isEmpty)
    .sort((a, b) => a.start.compareTo(b.start));
  if (mode === 'selection' && ranges.length === 0) throw new Error('请先选中要朗读的文字。');
  const doc = editor.document;
  const selected = mode !== 'document' && ranges.length > 0;
  const raw = selected ? ranges.map(range => doc.getText(range)).join('\n') : doc.getText();
  const text = readableText(raw, doc.languageId);
  if (!text) throw new Error('这段内容没有可朗读的文字。');
  return text;
}

async function promptKey(secrets) {
  const key = await vscode.window.showInputBox({
    title: '设置 OpenAI API Key',
    prompt: '输入有 Realtime 权限的 OpenAI API Key，保存到 VS Code 安全存储。',
    password: true, ignoreFocusOut: true,
    validateInput: value => /^[!-~]+$/.test(value.trim()) ? undefined : '请输入有效的 API Key。',
  });
  if (!key) return;
  await secrets.store(keyName, key.trim());
  return key.trim();
}

async function findKey(context) {
  const stored = await context.secrets.get(keyName);
  if (stored) return stored;
  if (process.env.OPENAI_API_KEY?.trim()) return process.env.OPENAI_API_KEY.trim();
  const profile = require('./build/runtime/personal-film-styles/bytefront-goo/starter/profiles/en-cedar.json');
  try {
    const { stdout } = await runFile('/usr/bin/security', ['find-generic-password',
      '-a', userInfo().username, '-s', profile.keychain_service, '-w'], { timeout: 10000 });
    if (stdout.trim()) return stdout.trim();
  } catch {
    // On a Mac without the WPS credential, offer the extension's own secure input.
  }
}

function activate(context) {
  const output = vscode.window.createOutputChannel('OpenAI 文档朗读');
  const status = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 60);
  status.name = 'OpenAI 朗读进度';
  const transport = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 59);
  transport.name = '暂停或继续朗读';
  let current;
  let requestNumber = 0;
  let hideTimer;
  context.subscriptions.push(output, status, transport);

  function showStatus(state) {
    clearTimeout(hideTimer);
    const completed = state.phase === 'completed';
    const icon = phaseIcons[state.phase];
    status.text = '$(' + icon + ') ' + phaseNames[state.phase] + ' ' + statusBarTrack(state)
      + ' ' + state.progress + '% · ' + state.segment + '/' + state.segments;
    const details = progressDetails(state);
    status.tooltip = details + '\n█ 已播放　▒ 已缓冲待播　░ 待缓冲';
    status.accessibilityInformation = {
      label: phaseNames[state.phase] + '，' + details + (completed ? '' : '，点击停止朗读'),
    };
    status.command = undefined;
    if (completed) {
      transport.hide();
      hideTimer = setTimeout(() => status.hide(), 7000);
    } else {
      status.tooltip += '\n点击停止朗读';
      status.command = 'leoReadAloud.stop';
      const paused = state.phase === 'paused';
      transport.text = paused ? '$(play) 继续' : '$(debug-pause) 暂停';
      transport.tooltip = paused ? '从暂停处继续朗读' : '暂停朗读';
      transport.command = paused ? 'leoReadAloud.resume' : 'leoReadAloud.pause';
      transport.show();
    }
    status.show();
  }

  function closeSession() {
    if (!current) return;
    const { child, notification } = current;
    current = undefined;
    transport.hide();
    notification.finish();
    child.stdin.end(); // EOF also stops playback if the extension host closes.
    void vscode.commands.executeCommand('setContext', 'leoReadAloud.active', false);
    void vscode.commands.executeCommand('setContext', 'leoReadAloud.paused', false);
  }

  function stop() {
    ++requestNumber;
    clearTimeout(hideTimer);
    if (current) output.appendLine('已停止');
    closeSession();
    status.hide();
  }

  function startWorker(text, key) {
    closeSession();
    const options = config();
    const voice = options.get('voice');
    const speed = options.get('playbackSpeed');
    const script = join(context.extensionPath, 'worker.py');
    const child = spawn('/usr/bin/python3', ['-I', '-B', '-u', script], {
      cwd: context.extensionPath, stdio: ['pipe', 'pipe', 'ignore'],
    });
    const notification = createPlaybackNotification(() => {
      if (current?.child === child) stop();
    });
    current = { child, notification };
    void vscode.commands.executeCommand('setContext', 'leoReadAloud.active', true);
    output.appendLine('开始朗读 · OpenAI · ' + voice + ' · 播放 ' + speed + '×');
    showStatus(initialProgress);
    let previousPhase;
    let previousSegment;

    function failed(message) {
      if (current?.child !== child) return;
      closeSession();
      status.hide();
      output.appendLine('朗读失败 · ' + message);
      void vscode.window.showErrorMessage(message);
    }

    const lines = createInterface({ input: child.stdout });
    lines.on('line', line => {
      if (current?.child !== child || !line.startsWith('{')) return;
      let state;
      try { state = JSON.parse(line); } catch { return; }
      if (state.phase === 'error') return failed(state.error);
      if (!Object.hasOwn(phaseIcons, state.phase)) return;
      if ((previousPhase === 'paused') !== (state.phase === 'paused')) {
        void vscode.commands.executeCommand('setContext', 'leoReadAloud.paused', state.phase === 'paused');
      }
      if (previousPhase !== state.phase || previousSegment !== state.segment) {
        output.appendLine(phaseNames[state.phase] + ' · ' + state.progress + '% · 缓冲 '
          + state.buffered + '% · 第 ' + state.segment + '/' + state.segments + ' 段');
      }
      previousPhase = state.phase;
      previousSegment = state.segment;
      showStatus(state);
      notification.update(state);
      if (state.phase === 'completed') closeSession();
    });
    child.stdin.on('error', () => failed('与本机播放器的连接已中断。'));
    child.on('error', () => failed('无法启动本机 Python 3，请检查 Command Line Tools 安装。'));
    child.on('close', () => failed('本机朗读进程意外退出，请检查安装包和 Mac 音频输出。'));
    child.stdin.write(JSON.stringify({ key, text, voice, playbackSpeed: speed,
      synthesisSpeed: options.get('synthesisSpeed') }) + '\n');
  }

  async function read(getText, previewLabel) {
    const number = ++requestNumber;
    try {
      const text = getText();
      let key = await findKey(context);
      if (number !== requestNumber) return;
      if (!key) key = await promptKey(context.secrets);
      if (key && number === requestNumber) {
        if (previewLabel) output.appendLine(previewLabel + ' · ' + [...text].length + ' 个字符');
        startWorker(text, key);
      }
    } catch (error) {
      if (number === requestNumber) void vscode.window.showErrorMessage(error.message);
    }
  }

  function readEditor(mode, resource) {
    return read(() => {
      const active = vscode.window.activeTextEditor;
      if (resource instanceof vscode.Uri && active?.document.uri.toString() !== resource.toString()) {
        const view = vscode.window.visibleTextEditors.find(editor => editor.document.uri.toString() === resource.toString());
        return editorText(view, mode);
      }
      return editorText(active, mode);
    });
  }

  function readPreview(text, label) {
    return read(() => {
      if (typeof text !== 'string' || !text.trim()) throw new Error(label + '没有可朗读的文字。');
      if (text.length > 40000 || [...text].length > 20000) {
        throw new Error(label + '超过 20,000 个字符。请选中较短的一段文字。');
      }
      return text;
    }, label);
  }

  const commands = {
    read: resource => readEditor('auto', resource),
    selection: resource => readEditor('selection', resource),
    document: resource => readEditor('document', resource),
    previewSection: text => readPreview(text, '预览章节'),
    previewSelection: arg => readPreview(typeof arg === 'string' ? arg : arg?.leoReadAloudSelectedText, '预览选区'),
    pause: () => current?.child.stdin.write(JSON.stringify({ paused: true }) + '\n'),
    resume: () => current?.child.stdin.write(JSON.stringify({ paused: false }) + '\n'),
    stop,
    settings: () => vscode.commands.executeCommand('workbench.action.openSettings', '@ext:leoguolabs.vscode-read-aloud'),
    setKey: async () => {
      if (await promptKey(context.secrets)) void vscode.window.showInformationMessage('OpenAI API Key 已保存。');
    },
  };
  for (const [name, handler] of Object.entries(commands)) {
    context.subscriptions.push(vscode.commands.registerCommand('leoReadAloud.' + name, handler));
  }
  context.subscriptions.push(vscode.workspace.onDidChangeConfiguration(event => {
    if (current && event.affectsConfiguration('leoReadAloud.playbackSpeed')) {
      const playbackSpeed = config().get('playbackSpeed');
      current.child.stdin.write(JSON.stringify({ playbackSpeed }) + '\n');
      output.appendLine('播放速度 · ' + playbackSpeed + '×');
    }
  }));
  // Dispose the active session before VS Code releases the UI resources.
  context.subscriptions.push({ dispose() { ++requestNumber; clearTimeout(hideTimer); closeSession(); } });
}

module.exports = { activate };
