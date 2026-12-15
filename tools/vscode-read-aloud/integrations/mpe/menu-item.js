n1.default.createElement($menuItem, {
  id: "leo-read-aloud-selection",
  className: "leo-read-menu-item",
  hidden: ({props}) => !props?.leoReadAloud,
  onClick: ({props, event}) => {
    const selection = props?.leoReadAloud;
    if (event?.isTrusted && selection && selection.uri === C.current) {
      a("leoReadAloudSelection", [selection.uri, selection.text]);
    }
  }
}, n1.default.createElement($menuIcon, {
  // Match the size, spacing and current text color of MPE's own menu icons.
  path: "M3 9v6h4l5 5V4L7 9H3zm11 7.5v-2.1a3 3 0 0 0 0-4.8V7.5a5 5 0 0 1 0 9zm0 4v-2.1a7 7 0 0 0 0-12.8V3.5a9 9 0 0 1 0 17z",
  size: 0.8,
  className: "mr-2",
  "aria-hidden": true
}), "阅读"),
