const enabled = document.querySelector('#enabled');
const preload = document.querySelector('#preload');
const secret = document.querySelector('#secret');
const save = document.querySelector('#save');
const remove = document.querySelector('#remove');
const statusLine = document.querySelector('output');
const local = chrome.storage.local;
const manifest = chrome.runtime.getManifest();
document.querySelector('#version').textContent = 'v' + manifest.version;
const hasComposer = manifest.content_scripts.some(script => script.js?.includes('composer.js'));
document.querySelector('#composer-status').textContent = hasComposer
  ? '点击评论框旁的「译成英文」即可替换草稿。发布仍需手动确认。'
  : '当前版本未加载评论翻译。请在 Chrome 扩展管理页重新加载本扩展，再打开帖子。';

local.get(['enabled', 'apiKey', 'lastError', 'preload']).then(settings => {
  enabled.checked = settings.enabled !== false;
  preload.checked = settings.preload !== false;
  preload.disabled = !enabled.checked;
  remove.hidden = !settings.apiKey;
  statusLine.textContent = settings.lastError || (settings.apiKey ? '已配置 Terra' : '请先配置密钥');
});
enabled.onchange = () => {
  preload.disabled = !enabled.checked;
  local.set({ enabled: enabled.checked });
};
preload.onchange = () => local.set({ preload: preload.checked });
document.querySelector('form').onsubmit = async event => {
  event.preventDefault();
  save.disabled = true;
  statusLine.textContent = '正在测试 Terra…';
  try {
    const key = secret.value.trim();
    const result = await chrome.runtime.sendMessage({ type: 'test', key });
    if (result.error) throw new Error(result.error);
    await local.set({ apiKey: key, enabled: enabled.checked, lastError: '' });
    secret.value = '';
    remove.hidden = false;
    statusLine.textContent = '已保存 · ' + result.sample;
  } catch (error) {
    statusLine.textContent = '未保存 · ' + error.message;
  } finally {
    save.disabled = false;
  }
};
remove.onclick = async () => {
  await local.remove(['apiKey', 'lastError']);
  await chrome.storage.session.clear();
  secret.value = '';
  remove.hidden = true;
  statusLine.textContent = '已移除';
};
