(function () {
    "use strict";

    var labels = {
        idle: "等待选区",
        preparing: "正在生成语音",
        playing: "正在朗读",
        buffering: "正在缓存下一段",
        stopped: "已停止",
        completed: "朗读完成",
        error: "朗读失败"
    };
    var phase = document.getElementById("phase");
    var percent = document.getElementById("percent").firstChild;
    var track = document.querySelector(".track");
    var buffered = document.getElementById("buffered");
    var played = document.getElementById("played");
    var detail = document.getElementById("detail");
    var stop = document.getElementById("stop");
    var stopping = false;

    function setLabel(element, text) {
        if (element.textContent !== text) {
            element.textContent = text;
        }
    }

    async function refresh() {
        var active = false;
        try {
            var state = await window.readAloudRequest("/status");
            active = ["preparing", "playing", "buffering"].includes(state.phase);
            setLabel(phase, labels[state.phase]);
            percent.nodeValue = String(state.progress);
            track.setAttribute("aria-valuenow", String(state.progress));
            track.setAttribute("aria-valuetext",
                "已播放 " + state.progress + "%，已缓存 " + state.buffered + "%");
            played.style.transform = "scaleX(" + state.progress / 100 + ")";
            buffered.style.transform = "scaleX(" + state.buffered / 100 + ")";
            setLabel(detail, state.error || (state.segments
                ? "第 " + state.segment + " / " + state.segments + " 段"
                : "选中文字后，点击「朗读选区」。"));
        } catch (_) {
            setLabel(phase, "本机服务未连接");
        }
        stop.disabled = stopping || !active;
        window.setTimeout(refresh, active ? 300 : 1000);
    }

    stop.addEventListener("click", async function () {
        stopping = true;
        stop.disabled = true;
        try {
            await window.readAloudRequest("/stop", {});
        } catch (error) {
            alert(error.message);
        } finally {
            stopping = false;
        }
    });

    void refresh();
})();
