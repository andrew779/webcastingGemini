const vm = require("node:vm");
const assert = require("node:assert/strict");
const messages = [], events = {}, ticks = {};
const location = { href: "https://example.org/play/1" };
const video = {
    src: "https://S1-A1.global-cdn.me./a.mp4", paused: false, duration: 30, currentTime: 0,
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
const times = () => messages.filter(m => m.kind === "time");
video.currentTime = 190;
events.timeupdate();
assert.equal(times().length, 1);
assert.equal(times()[0].url, "https://example.org/second.m3u8");
assert.equal(times()[0].time, 190);
video.currentTime = 190.4;
events.timeupdate();
assert.equal(times().length, 1, "small steps are not reported");
events.pause();
assert.equal(times()[1].time, 190.4, "a pause reports the exact position");
video.currentTime = 60;
events.seeked();
assert.equal(times()[2].time, 60);
video.duration = Infinity;
video.currentTime = 500;
events.timeupdate();
video.duration = 1800;
video.src = "blob:https://example.org/1";
events.timeupdate();
assert.equal(times().length, 3, "live streams and blobs have no reusable position");
console.log("Passed ad exclusion, player detection, episode change, and playback position");
