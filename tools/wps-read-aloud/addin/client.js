(function () {
    "use strict";

    var token = "__LOCAL_READ_ALOUD_TOKEN__";

    window.readAloudRequest = async function (route, payload) {
        var options = {
            headers: { "X-WPS-Read-Aloud": token },
            cache: "no-store"
        };
        if (payload !== undefined) {
            options.method = "POST";
            options.headers["Content-Type"] = "application/json";
            options.body = JSON.stringify(payload);
        }
        var response;
        try {
            response = await fetch(route, options);
        } catch (_) {
            throw new Error("无法连接本机朗读服务。");
        }
        if (!response.ok) {
            var result = await response.json();
            throw new Error(result.error);
        }
        if (route === "/status" || route === "/settings") {
            return response.json();
        }
    };
})();
