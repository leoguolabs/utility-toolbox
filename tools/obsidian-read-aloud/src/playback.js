const { spawn } = require('node:child_process');
const { join } = require('node:path');
const { createInterface } = require('node:readline');
const { Notice, setIcon } = require('obsidian');

const phaseLabels = {
  preparing: '正在合成',
  buffering: '正在缓冲',
  playing: '正在朗读',
  paused: '已暂停',
  completed: '朗读完成',
};

class Playback {
  constructor(status, directory, onStop) {
    this.directory = directory;
    this.status = status;
    status.addClass('leo-read-status');
    this.progress = status.createEl('span', { cls: 'leo-read-progress', attr: { role: 'progressbar' } });
    this.pauseButton = status.createEl('button', { type: 'button', cls: 'clickable-icon' });
    this.pauseButton.addEventListener('click', () => this.setPaused(!this.wantsPause));
    this.stopButton = status.createEl('button', {
      type: 'button', cls: 'clickable-icon', attr: { 'aria-label': '停止朗读', title: '停止朗读' },
    });
    setIcon(this.stopButton, 'square');
    this.stopButton.addEventListener('click', onStop);
    status.hidden = true;
  }

  start(text, key, options) {
    this.stop();
    const child = spawn('/usr/bin/python3', ['-I', '-B', '-u', join(this.directory, 'worker.py')], {
      cwd: this.directory, stdio: ['pipe', 'pipe', 'ignore'],
    });
    this.child = child;
    this.show({ phase: 'preparing', progress: 0, buffered: 0, segment: 1, segments: '…' });
    const fail = message => {
      if (this.child !== child) return;
      this.stop();
      new Notice(message, 8000);
    };
    child.on('error', () => fail('无法启动本机 Python 3，请检查 Command Line Tools 安装。'));
    child.on('close', () => fail('本机朗读进程意外退出，请检查插件安装和 Mac 音频输出。'));
    child.stdin.on('error', () => fail('与本机播放器的连接已中断。'));
    createInterface({ input: child.stdout }).on('line', line => {
      if (this.child !== child || !line.startsWith('{')) return;
      let state;
      try {
        state = JSON.parse(line);
      } catch {
        return;
      }
      if (state.phase === 'error') return fail(state.error);
      if (!Object.hasOwn(phaseLabels, state.phase)) return;
      this.show(state);
      if (state.phase === 'completed') {
        this.closeWorker();
        this.hideTimer = setTimeout(() => { this.status.hidden = true; }, 7000);
      }
    });
    const { voice, synthesisSpeed, playbackSpeed } = options;
    this.send({ text, key, voice, synthesisSpeed, playbackSpeed });
  }

  send(message) {
    this.child?.stdin.write(JSON.stringify(message) + '\n');
  }

  setPaused(paused) {
    if (!this.child) return;
    this.wantsPause = paused;
    this.send({ paused });
    this.updatePauseButton();
  }

  updatePauseButton() {
    const label = this.wantsPause ? '继续朗读' : '暂停朗读';
    this.pauseButton.setAttribute('aria-label', label);
    this.pauseButton.title = label;
    setIcon(this.pauseButton, this.wantsPause ? 'play' : 'pause');
  }

  show(state) {
    const { phase, progress, buffered, segment, segments } = state;
    const playedCells = Math.floor(progress / 10);
    const bufferedCells = Math.max(playedCells, Math.floor(buffered / 10));
    const track = '█'.repeat(playedCells) + '▒'.repeat(bufferedCells - playedCells) + '░'.repeat(10 - bufferedCells);
    const summary = phaseLabels[phase] + ' · 已播放 ' + progress + '% · 已缓冲 ' + buffered + '% · 第 ' + segment + '/' + segments + ' 段';
    this.status.dataset.phase = phase;
    this.progress.textContent = phaseLabels[phase] + ' ' + track + ' ' + progress + '% · ' + segment + '/' + segments;
    this.progress.title = summary;
    this.progress.setAttribute('aria-label', 'OpenAI 朗读进度');
    this.progress.setAttribute('aria-valuenow', String(progress));
    this.progress.setAttribute('aria-valuetext', summary);
    this.pauseButton.hidden = phase === 'completed';
    this.stopButton.hidden = phase === 'completed';
    this.updatePauseButton();
    this.status.hidden = false;
  }

  closeWorker() {
    const child = this.child;
    this.child = undefined;
    this.wantsPause = false;
    child?.stdin.end();
  }

  stop() {
    clearTimeout(this.hideTimer);
    this.closeWorker();
    this.status.hidden = true;
    delete this.status.dataset.phase;
  }
}

module.exports = { Playback };
