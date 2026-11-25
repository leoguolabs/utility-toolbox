(function () {
    "use strict";

    var paneIds = {};
    var action = 0;
    var pending = Promise.resolve();

    function watchPlayback(current) {
        window.setTimeout(async function () {
            if (current !== action) {
                return;
            }
            try {
                var state = await window.readAloudRequest("/status");
                if (current !== action) {
                    return;
                }
                if (["preparing", "playing", "buffering"].includes(state.phase)) {
                    watchPlayback(current);
                } else if (state.phase === "error") {
                    alert(state.error || "朗读失败，请重试。");
                }
            } catch (error) {
                if (current === action) {
                    alert(error.message);
                }
            }
        }, 1000);
    }

    function send(route, payload) {
        var current = ++action;
        pending = pending.then(async function () {
            await window.readAloudRequest(route, payload);
            if (route === "/speak" && current === action) {
                watchPlayback(current);
            }
        }).catch(function (error) {
            if (current === action) {
                alert(error.message);
            }
        });
    }

    function getPane(app, page) {
        if (paneIds[page] !== undefined) {
            try {
                return app.GetTaskPane(paneIds[page]);
            } catch (_) {
                // WPS can destroy a task pane when its document closes.
            }
        }
        return null;
    }

    function showPane(page, title, otherPage) {
        try {
            var app = window.Application || window.wps;
            var pane = getPane(app, page);
            if (!pane) {
                var url = new URL("./" + page + ".html", window.location.href).href;
                pane = app.CreateTaskPane(url, title);
                paneIds[page] = pane.ID;
                pane.Width = 300;
            }
            var other = getPane(app, otherPage);
            if (other && other.Visible) {
                other.Visible = false;
            }
            pane.Visible = true;
        } catch (_) {
            alert("WPS 无法打开" + title + "。");
        }
        return true;
    }

    window.ReadWpsSelection = function () {
        var text = "";
        var app = window.Application || window.wps;
        try {
            var selection = app.Selection;
            if (selection && Number(selection.Start) !== Number(selection.End)) {
                text = String(selection.Text || "")
                    .replace(/\r\n?/g, "\n")
                    .replace(/[\u0007\u000b\u000c]/g, "\n")
                    .replace(/[\u0000-\u0008\u000e-\u001f]/g, "")
                    .trim();
            }
        } catch (_) {
            alert("无法读取当前选区。请在 WPS 文字中选中一段文字后再试。");
            return true;
        }
        if (!text) {
            alert("请先在文档中选中要朗读的文字。");
            return true;
        }
        void send("/speak", { text: text });
        return true;
    };

    window.ShowWpsReadSettings = function () {
        return showPane("settings", "朗读设置", "progress");
    };

    window.ShowWpsReadProgress = function () {
        return showPane("progress", "朗读进度", "settings");
    };

    window.StopWpsReading = function () {
        void send("/stop", {});
        return true;
    };
})();
