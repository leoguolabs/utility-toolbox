(function () {
    "use strict";

    var form = document.getElementById("speech-settings");
    var fields = form.querySelector("fieldset");
    var provider = document.getElementById("provider");
    var voice = document.getElementById("voice");
    var ttsSpeed = document.getElementById("tts-speed");
    var ttsLabel = document.getElementById("tts-label");
    var ttsHint = document.getElementById("tts-hint");
    var playbackSpeed = document.getElementById("playback-speed");
    var ttsValue = document.getElementById("tts-value");
    var playbackValue = document.getElementById("playback-value");
    var save = document.getElementById("save-settings");
    var saveResult = document.getElementById("save-result");
    var volcengineKey = document.getElementById("volcengine-key");
    var azureCredentials = document.getElementById("azure-credentials");
    var azureRegion = document.getElementById("azure-region");
    var azureKey = document.getElementById("azure-key");
    var providers;
    var saved;
    var voices;
    var speeds;

    function showVoiceChoices() {
        var name = provider.value;
        var details = providers[name];
        voice.replaceChildren();
        Object.entries(details.voices).forEach(function (entry) {
            voice.add(new Option(entry[1], entry[0]));
        });
        voice.value = voices[name];
        ttsSpeed.min = details.speed_range[0];
        ttsSpeed.max = details.speed_range[1];
        ttsSpeed.value = speeds[name];
        volcengineKey.hidden = name !== "volcengine";
        azureCredentials.hidden = name !== "azure";
        ttsLabel.textContent = name === "azure" ? "生成节奏" : "生成语速";
        ttsHint.textContent = name === "azure"
            ? "数值越大，生成的语音越快。精确倍速由播放速度控制。"
            : "平台、音色和生成语速在下次朗读时生效。";
    }

    function syncFields() {
        var name = provider.value;
        voices[name] = voice.value;
        speeds[name] = ttsSpeed.valueAsNumber;
        ttsValue.value = speeds[name].toFixed(2) + (name === "azure" ? "" : "×");
        playbackValue.value = playbackSpeed.valueAsNumber.toFixed(2) + "×";
        save.disabled = name === saved.provider
            && playbackSpeed.valueAsNumber === saved.playback_speed
            && Object.keys(providers).every(function (key) {
                return voices[key] === saved.voices[key] && speeds[key] === saved.tts_speeds[key];
            });
    }

    function setSettings(settings) {
        saved = settings;
        voices = Object.assign({}, settings.voices);
        speeds = Object.assign({}, settings.tts_speeds);
        provider.value = settings.provider;
        playbackSpeed.value = settings.playback_speed;
        showVoiceChoices();
        syncFields();
    }

    async function loadSettings() {
        try {
            var settings = await window.readAloudRequest("/settings");
            providers = settings.providers;
            provider.replaceChildren();
            Object.entries(providers).forEach(function (entry) {
                provider.add(new Option(entry[1].label, entry[0]));
            });
            volcengineKey.open = !settings.volcengine_key_saved;
            document.getElementById("key-result").textContent = settings.volcengine_key_saved
                ? "已保存在钥匙串" : "";
            azureCredentials.open = !settings.azure_region;
            azureRegion.value = settings.azure_region;
            if (settings.azure_region) {
                azureKey.required = false;
                azureKey.placeholder = "已配置，留空可保留";
            }
            setSettings(settings);
            saveResult.textContent = "";
            fields.disabled = false;
        } catch (_) {
            saveResult.textContent = "正在连接朗读服务…";
            window.setTimeout(loadSettings, 1500);
        }
    }

    function updateDraft(event) {
        if (event.target === provider) {
            showVoiceChoices();
        }
        syncFields();
        saveResult.textContent = "";
    }

    provider.addEventListener("change", updateDraft);
    voice.addEventListener("change", updateDraft);
    ttsSpeed.addEventListener("input", updateDraft);
    playbackSpeed.addEventListener("input", updateDraft);

    form.addEventListener("submit", async function (event) {
        event.preventDefault();
        var settings = {
            provider: provider.value,
            voices: voices,
            tts_speeds: speeds,
            playback_speed: playbackSpeed.valueAsNumber
        };
        fields.disabled = true;
        try {
            setSettings(await window.readAloudRequest("/settings", settings));
            saveResult.textContent = "设置已保存";
        } catch (failure) {
            saveResult.textContent = failure.message;
        } finally {
            fields.disabled = false;
        }
    });

    function bindCredentialForm(formId, key, resultId, route, saveCredentials) {
        var credentialForm = document.getElementById(formId);
        var credentialFields = credentialForm.querySelector("fieldset");
        var result = document.getElementById(resultId);
        credentialForm.addEventListener("submit", async function (event) {
            event.preventDefault();
            credentialFields.disabled = true;
            result.textContent = "正在保存…";
            try {
                await saveCredentials(route, key.value.trim());
                key.value = "";
                result.textContent = "已保存在钥匙串";
            } catch (failure) {
                result.textContent = failure.message;
            } finally {
                credentialFields.disabled = false;
            }
        });
    }

    bindCredentialForm("key-form", document.getElementById("api-key"), "key-result",
        "/volcengine-key", function (route, key) {
            return window.readAloudRequest(route, {api_key: key});
        });
    bindCredentialForm("azure-form", azureKey, "azure-result", "/azure-credentials", async function (route, key) {
        var region = azureRegion.value.trim().toLowerCase();
        await window.readAloudRequest(route, {region: region, api_key: key});
        azureRegion.value = region;
        azureKey.required = false;
        azureKey.placeholder = "已配置，留空可保留";
    });

    void loadSettings();
})();
