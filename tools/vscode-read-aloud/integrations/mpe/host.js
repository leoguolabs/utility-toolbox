// Dispatch a fixed reader command for the preview instance which owns this event.
if (e?.command === 'leoReadAloudSection' || e?.command === 'leoReadAloudSelection') {
  const [sourceUri, text] = Array.isArray(e.args) ? e.args : [];
  if (!t() || t().toString() !== sourceUri || typeof text !== 'string' || text.length > 40002) return;
  const command = e.command === 'leoReadAloudSection' ? 'leoReadAloud.previewSection' : 'leoReadAloud.previewSelection';
  fa.commands.executeCommand(command, text).then(undefined, () => {
    fa.window.showErrorMessage('请安装并启用「OpenAI 文档朗读」1.4 或更高版本。');
  });
  return;
}
