const vm = require("node:vm");
const assert = require("node:assert/strict");
const messages = [], events = {}, ticks = {};
const location = { href: "https://example.org/play/1" };
const video = {
    src: "https://S1-A1.global-cdn.me./a.mp4", paused: false, duration: 30,
    getElementsByTagName: () => [],
    getBoundingClientRect: () => ({ width: 480, height: 270 }),
    addEventListener: (name, fn) => { events[name] = fn.bind(video); }
};
const document = {
    baseURI: location.href, title: "Show 第1集",
    querySelector: () => null, querySelectorAll: () => [],
    addEventListener: (name, fn) => { events[name] = fn; },
    getElementsByTagName: () => [video]
};
const window = {
    webkit: { messageHandlers: { videoHandler: { postMessage: m => messages.push(m) } } },
    addEventListener() {}
};
window.top = window;
vm.runInNewContext(require("node:fs").readFileSync(require.resolve("../webCastingGemini/Core/Services/VideoDetector.js"), "utf8"), {
    document, window, location, URL, navigator: { userAgent: "Test" },
    MutationObserver: class { observe() {} }, setInterval(fn, time) { ticks[time] = fn; }, setTimeout() {}
});
const found = () => messages.filter(m => m.kind === "video");
assert.equal(found().length, 0);
video.src = "https://s1-a2.global-cdn.me/first.mp4";
video.duration = 1800;
events.playing();
assert.equal(found()[0].episode, "第1集");
assert.ok(found()[0].primary && found()[0].playing);
const link = { closest: () => link, getAttribute: () => "", textContent: "第2集" };
events.click({target: link});
location.href += "#2";
document.title = "Show 第2集";
ticks[800]();
ticks[5000]();
assert.equal(found().length, 1);
video.src = "https://example.org/second.m3u8";
events.playing();
assert.equal(found()[1].episode, "第2集");
assert.equal(messages.filter(m => m.kind === "route").length, 1);
console.log("Passed ad exclusion, player detection, and episode change");
