// VS Code reads data-vscode-context from the clicked element as the event bubbles.
window.addEventListener('contextmenu', event => {
  const target = event.target;
  if (!event.isTrusted || !(target instanceof Element)) return;
  const preview = target.closest('.markdown-body');
  const selection = window.getSelection();
  const text = preview && selection && !selection.isCollapsed
    && preview.contains(selection.anchorNode) && preview.contains(selection.focusNode)
    ? selection.toString() : '';

  const previous = target.getAttribute('data-vscode-context');
  const context = previous ? JSON.parse(previous) : {};
  context.leoReadAloudHasSelection = Boolean(text.trim());
  context.leoReadAloudSelectedText = text.slice(0, 40002);
  const snapshot = JSON.stringify(context);
  target.setAttribute('data-vscode-context', snapshot);
  // The workbench now owns its copy. Do not leave selected prose on the element.
  setTimeout(() => {
    if (target.getAttribute('data-vscode-context') !== snapshot) return;
    if (previous === null) target.removeAttribute('data-vscode-context');
    else target.setAttribute('data-vscode-context', previous);
  }, 0);
}, true);
