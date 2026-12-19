/* HeyMate landing: recorded answer switcher and copy button. */
(function () {
  "use strict";
  var still = matchMedia("(prefers-reduced-motion: reduce)");
  var CLIPS = {
    biryani: { name: "Chicken biryani · 2D explainer", poster: "biryani-960.webp", src: "biryani.mp4", label: "HeyMate drawing a chicken biryani explanation over the desktop" },
    camera: { name: "Raspberry Pi camera · Diagram", poster: "camera-960.webp", src: "camera.mp4", label: "HeyMate drawing where a camera connects to a Raspberry Pi" },
    board: { name: "Circuit board · 3D model", poster: "board-960.webp", src: "board.mp4", label: "HeyMate showing a labelled 3D circuit board over the desktop" }
  };
  var video = document.getElementById("clip");
  var clipName = document.querySelector("[data-clip-name]");
  var buttons = Array.prototype.slice.call(document.querySelectorAll("[data-clip]"));
  function play() { if (video && !still.matches) video.play().catch(function () {}); }
  if (video) {
    // Play only while the demo is on screen.
    new IntersectionObserver(function (entries) {
      entries.forEach(function (e) { if (e.isIntersecting) play(); else video.pause(); });
    }, { threshold: 0.35 }).observe(video);
    video.addEventListener("click", function () { if (video.paused) video.play().catch(function () {}); else video.pause(); });
  }
  buttons.forEach(function (btn) {
    btn.addEventListener("click", function () {
      var c = CLIPS[btn.getAttribute("data-clip")];
      buttons.forEach(function (b) { b.setAttribute("aria-pressed", String(b === btn)); });
      video.pause();
      video.poster = "assets/video/visual-answers/" + c.poster;
      video.src = "assets/video/visual-answers/" + c.src + "?v=short-1";
      video.setAttribute("aria-label", c.label);
      clipName.textContent = c.name;
      play();
    });
  });
  document.querySelectorAll("[data-copy]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      var text = btn.getAttribute("data-copy");
      var done = function (msg) { btn.textContent = msg; setTimeout(function () { btn.textContent = "Copy"; }, 1600); };
      if (navigator.clipboard) navigator.clipboard.writeText(text).then(function () { done("Copied"); }, function () { done("Select it"); });
      else done("Select it");
    });
  });
})();
