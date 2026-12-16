const enabled = document.querySelector('#enabled');
const secret = document.querySelector('#secret');
const save = document.querySelector('#save');
const remove = document.querySelector('#remove');
const statusLine = document.querySelector('output');
const local = chrome.storage.local;

local.get(['enabled', 'apiKey', 'lastError']).then(settings => {
  enabled.checked = settings.enabled !== false;
  remove.hidden = !settings.apiKey;
  statusLine.textContent = settings.lastError || (settings.apiKey ? '已配置 Terra' : '请先配置密钥');
});
enabled.onchange = () => local.set({ enabled: enabled.checked });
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
