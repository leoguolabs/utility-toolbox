// MPE passes these props to each item of this particular context menu.
const event = $menuEvent.event?.nativeEvent || $menuEvent.event;
const selection = window.getSelection();
if ($desktop && event?.isTrusted && $preview?.contains(event.target)
    && selection && !selection.isCollapsed
    && $preview.contains(selection.anchorNode) && $preview.contains(selection.focusNode)) {
  const text = selection.toString();
  if (text.trim()) {
    $menuEvent = { ...$menuEvent, props: { ...$menuEvent.props, leoReadAloud: { uri: $source, text: text.slice(0, 40002) } } };
  }
}
