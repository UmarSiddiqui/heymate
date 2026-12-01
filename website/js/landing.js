// HeyMate landing: nav state, recorded answers, and "Watch the mates build
// this page". The page is finished by default. Play turns it back into a
// wireframe, and Milo, Tide, Peach and Nova leave their desks as cursors and
// build each section as the visitor scrolls to it (the page never scrolls on
// its own), then go back to their MacBooks.
(function () {
  "use strict";

  var still = matchMedia("(prefers-reduced-motion: reduce)");
  var sleep = function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };

  // Nav hairline once the page scrolls.
  var nav = $(".nav");
  var onScroll = function () { nav.classList.toggle("scrolled", scrollY > 8); };
  addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  // Recorded answers.
  var CLIPS = {
    biryani: { name: "Chicken biryani · 2D explainer", poster: "biryani-960.webp", src: "biryani.mp4", label: "HeyMate drawing a chicken biryani explanation over the desktop" },
    camera: { name: "Raspberry Pi camera · Connection diagram", poster: "camera-960.webp", src: "camera.mp4", label: "HeyMate drawing where a camera connects to a Raspberry Pi" },
    board: { name: "Circuit board · 3D model", poster: "board-960.webp", src: "board.mp4", label: "HeyMate showing a labelled 3D circuit board over the desktop" }
  };
  var video = $("#clip"), clipName = $("[data-clip-name]");
  $$("[data-clip]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      var c = CLIPS[btn.getAttribute("data-clip")];
      $$("[data-clip]").forEach(function (b) { b.setAttribute("aria-pressed", String(b === btn)); });
      video.pause();
      video.poster = "assets/video/visual-answers/" + c.poster;
      video.src = "assets/video/visual-answers/" + c.src + "?v=short-1";
      video.setAttribute("aria-label", c.label);
      clipName.textContent = c.name;
      if (!still.matches) video.play().catch(function () {});
    });
  });

  var root = document.documentElement;
  // ---------- The notch's Today deck ----------
  // Cards deal out of the "4 things" card one at a time, like the app, and
  // the yellow plan sheet slides out beside whichever card you look at.
  (function today() {
    var screen = $("[data-today]");
    if (!screen) return;
    var cluster = $("[data-today-cluster]"), source = $("[data-today-source]"), pad = $("[data-today-plan]");
    var tiles = $$("[data-tile]", cluster);
    var narrow = matchMedia("(max-width: 860px)");
    var TILTS = [-2.2, 1.6, -1.1, 2.4];
    var active = -1, hovering = false, cycle = 0, dealt = false, dealing = 0;

    function placePad(tile) {
      if (narrow.matches) { pad.style.removeProperty("--px"); pad.style.removeProperty("--py"); return; }
      var c = cluster.getBoundingClientRect(), t = tile.getBoundingClientRect();
      var toRight = t.left + t.width / 2 < c.left + c.width / 2;
      var x = toRight ? t.right - c.left - 12 : t.left - c.left - pad.offsetWidth + 12;
      x = Math.max(-10, Math.min(c.width - pad.offsetWidth + 10, x));
      pad.style.setProperty("--px", x.toFixed(0) + "px");
      pad.style.setProperty("--py", (t.top - c.top + 14).toFixed(0) + "px");
    }
    function activate(i) {
      if (i === active) return;
      active = i;
      tiles.forEach(function (t, k) { t.classList.toggle("active", k === i); });
      pad.textContent = "";
      pad.appendChild($("template", tiles[i]).content.cloneNode(true));
      placePad(tiles[i]);
      pad.classList.add("show");
    }
    function resetTilt(t) { t.style.setProperty("--tilt", TILTS[+t.getAttribute("data-tile") % 4] + "deg"); }
    function tuck() {
      dealt = false;
      clearTimeout(dealing);
      var s = source.getBoundingClientRect();
      tiles.forEach(function (t, k) {
        t.classList.remove("tucked", "active");
        resetTilt(t);
        var r = t.getBoundingClientRect();
        t.style.setProperty("--dx", (s.left + s.width / 2 - (r.left + r.width / 2)).toFixed(0) + "px");
        t.style.setProperty("--dy", (s.top + s.height / 2 - (r.top + r.height / 2)).toFixed(0) + "px");
        t.style.setProperty("--tilt", (k % 2 ? 1 : -1) * (6 + k % 3 * 3) + "deg");
        t.classList.add("tucked");
      });
      pad.classList.remove("show");
      active = -1;
    }
    function startCycle() {
      clearInterval(cycle);
      if (still.matches) return;
      cycle = setInterval(function () {
        if (hovering || !dealt || document.hidden) return;
        activate((active + 1) % tiles.length);
      }, 3200);
    }
    function deal() {
      if (dealt) return;
      dealt = true;
      if (still.matches) {
        tiles.forEach(function (t) { t.classList.remove("tucked"); resetTilt(t); });
        activate(0);
        return;
      }
      tiles.forEach(function (t, k) {
        setTimeout(function () { resetTilt(t); t.classList.remove("tucked"); }, 160 + k * 110);
      });
      dealing = setTimeout(function () { activate(0); startCycle(); }, 160 + tiles.length * 110 + 380);
    }
    function showAll() {
      if (dealt) return;
      dealt = true;
      tiles.forEach(function (t) { t.classList.remove("tucked"); resetTilt(t); });
      activate(0);
      startCycle();
    }

    tiles.forEach(function (t, k) {
      t.addEventListener("pointerenter", function () { hovering = true; if (dealt && !t.classList.contains("tucked")) activate(k); });
      t.addEventListener("focus", function () { if (dealt) activate(k); });
    });
    cluster.addEventListener("pointerleave", function () { hovering = false; });
    // Re-measure once a card finishes moving, so the sheet never lands where a card used to be.
    tiles.forEach(function (t) {
      t.addEventListener("transitionend", function (e) {
        if (active >= 0 && (e.propertyName === "translate" || e.propertyName === "scale")) placePad(tiles[active]);
      });
    });
    addEventListener("resize", function () { if (active >= 0) placePad(tiles[active]); });

    // Deal when the deck first scrolls into view.
    tuck();
    new IntersectionObserver(function (entries, io) {
      if (entries[0].isIntersecting && !root.classList.contains("building")) { deal(); io.disconnect(); }
    }, { threshold: 0.35 }).observe(screen);

    // In build mode the deck tucks away with the wireframe and deals once its mate builds it.
    var holder = screen.closest("[data-b]");
    var wasBuilt = false;
    new MutationObserver(function () {
      var built = holder.classList.contains("is-built");
      if (built && !wasBuilt) setTimeout(deal, 250);
      wasBuilt = built;
    }).observe(holder, { attributes: true, attributeFilter: ["class"] });
    document.addEventListener("heymate:unbuild", tuck);
    document.addEventListener("heymate:built", showAll);
  })();

  // ---------- The build ----------
  var desk = $(".desk");
  var status = $("[data-desk-status]");
  var label = $("[data-desk-label]");
  var bar = $("[data-desk-bar]");
  var MATES = ["milo", "tide", "peach", "nova"];
  var NAMES = { milo: "Milo", tide: "Tide", peach: "Peach", nova: "Nova" };
  var cursors = {}, seats = {}, pos = {};
  MATES.forEach(function (m) {
    cursors[m] = $('[data-cursor="' + m + '"]');
    seats[m] = $('[data-seat="' + m + '"]');
    pos[m] = { x: 0, y: 0 };
  });

  var run = 0;          // increments on every play or skip, so old runs stop
  var playing = false;
  var PACE = 1.4;       // stretches every build motion; raise to slow the build down

  function docRect(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height };
  }
  function seatPoint(m) {
    var r = seats[m].getBoundingClientRect();
    return { x: r.left + scrollX + r.width / 2, y: r.top + scrollY + 6 };
  }
  function place(m, x, y, ms) {
    var c = cursors[m];
    c.style.transition = ms ? "transform " + ms + "ms cubic-bezier(.3,.75,.2,1), opacity .2s" : "opacity .2s";
    c.style.transform = "translate(" + x.toFixed(1) + "px," + y.toFixed(1) + "px)";
    pos[m] = { x: x, y: y };
  }
  function travel(m, x, y) {
    var d = Math.hypot(x - pos[m].x, y - pos[m].y);
    var ms = Math.round(Math.min(520, Math.max(220, 160 + d * 0.28)) * PACE);
    if (still.matches) ms = 0;
    place(m, x, y, ms);
    return sleep(ms);
  }
  function say(m, text) {
    var i = $("[data-say]", cursors[m]);
    if (text) { i.textContent = " · " + text; i.classList.add("show"); }
    else i.classList.remove("show");
  }
  function press(m) {
    var c = cursors[m];
    c.classList.remove("press"); void c.offsetWidth; c.classList.add("press");
  }

  // Typing: walk the element's text nodes so inline markup like <kbd> survives.
  function typeIn(el, m, myRun) {
    var walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    var nodes = [], n;
    while ((n = walker.nextNode())) { nodes.push({ node: n, text: n.nodeValue }); n.nodeValue = ""; }
    var total = nodes.reduce(function (s, t) { return s + t.text.length; }, 0);
    var budget = Math.min(700, Math.max(220, total * 8)) * PACE;
    var per = budget / Math.max(1, total);
    var caret = document.createElement("span");
    caret.className = "caret";
    caret.style.background = "var(--" + m + ")";
    el.classList.add("is-built");
    return new Promise(function (resolve) {
      var i = 0, shown = 0, start = performance.now();
      (function step(now) {
        if (myRun !== run) { finishText(); return resolve(); }
        var want = Math.min(total, Math.floor((now - start) / per));
        while (shown < want && i < nodes.length) {
          var t = nodes[i], have = t.node.nodeValue.length, take = Math.min(t.text.length - have, want - shown);
          t.node.nodeValue = t.text.slice(0, have + take);
          shown += take;
          t.node.after(caret);
          if (t.node.nodeValue.length >= t.text.length) i++;
        }
        // The mate's cursor rides along with the caret.
        var cr = caret.getBoundingClientRect();
        if (cr.height) place(m, cr.right + scrollX + 2, cr.top + scrollY + cr.height * 0.7, 0);
        if (shown >= total) { finishText(); return resolve(); }
        requestAnimationFrame(step);
      })(start);
    });
    function finishText() {
      nodes.forEach(function (t) { t.node.nodeValue = t.text; });
      caret.remove();
    }
  }

  async function buildOne(m, el, myRun) {
    if (myRun !== run) return;
    var r = docRect(el);
    var act = el.getAttribute("data-act");
    var tx = act === "type" ? r.x + 6 : r.x + Math.min(r.w * 0.5, 160);
    var ty = act === "type" ? r.y + Math.min(r.h * 0.4, 30) : r.y + Math.min(r.h * 0.45, 120);
    say(m, el.getAttribute("data-say"));
    await travel(m, tx, ty);
    if (myRun !== run) return;
    press(m);
    if (act === "type") {
      await typeIn(el, m, myRun);
    } else if (act === "paint") {
      el.classList.add("is-built", "wipe");
      // Sweep across while the piece wipes in.
      place(m, r.x + r.w - 20, ty + 10, 640 * PACE);
      await sleep(still.matches ? 0 : 680 * PACE);
    } else {
      el.style.setProperty("--ox", (tx - r.x) + "px");
      el.style.setProperty("--oy", (ty - r.y) + "px");
      el.classList.add("is-built", "arrive");
      await sleep(still.matches ? 0 : 360 * PACE);
    }
  }

  async function review(el, myRun) {
    // Nova signs off on a section's headline.
    var r = docRect(el);
    say("nova", "looks good");
    await travel("nova", r.x + Math.min(r.w, 520) + 14, r.y + 12);
    if (myRun !== run) return;
    press("nova");
    var mark = document.createElement("span");
    mark.className = "check-mark";
    mark.style.left = (r.x + Math.min(r.w, 520) - 4) + "px";
    mark.style.top = (r.y - 14) + "px";
    document.body.appendChild(mark);
    setTimeout(function () { mark.remove(); }, 1200);
    await sleep(still.matches ? 0 : 320 * PACE);
  }

  // A section builds once the visitor scrolls it into view, or once the
  // page can scroll no further (short last sections).
  function inView(section) {
    var r = section.getBoundingClientRect();
    var atBottom = innerHeight + scrollY >= document.documentElement.scrollHeight - 4;
    return r.top < innerHeight * 0.72 || (atBottom && r.top < innerHeight);
  }
  function waitForView(section, myRun) {
    if (inView(section)) return Promise.resolve();
    return new Promise(function (resolve) {
      function check() {
        if (myRun !== run || inView(section)) {
          removeEventListener("scroll", check);
          removeEventListener("resize", check);
          resolve();
        }
      }
      addEventListener("scroll", check, { passive: true });
      addEventListener("resize", check);
    });
  }

  function leaveDesks() {
    MATES.forEach(function (m, i) {
      var p = seatPoint(m);
      place(m, p.x, p.y, 0);
      seats[m].classList.remove("home");
      setTimeout(function () {
        seats[m].classList.add("away");
        cursors[m].classList.add("on");
      }, i * 70);
    });
  }

  async function goHome(myRun) {
    say("milo"); say("tide"); say("peach"); say("nova");
    await Promise.all(MATES.map(async function (m, i) {
      await sleep(i * 90);
      var p = seatPoint(m);
      await travel(m, p.x, p.y);
      cursors[m].classList.remove("on");
      seats[m].classList.remove("away");
      seats[m].classList.add("home");
    }));
  }

  function setStatus(text) { status.textContent = text; }

  async function play() {
    var myRun = ++run;
    playing = true;
    var started = performance.now();
    var sections = $$("[data-build]");
    // Back to a wireframe.
    $$("[data-b]").forEach(function (el) { el.classList.remove("is-built", "arrive", "wipe"); });
    root.classList.add("building");
    document.dispatchEvent(new Event("heymate:unbuild"));
    desk.classList.remove("done");
    label.textContent = "Skip";
    bar.style.width = "0%";
    setStatus("Leaving their desks…");
    await sleep(80);
    leaveDesks();
    await sleep(still.matches ? 0 : 360);

    for (var s = 0; s < sections.length; s++) {
      if (myRun !== run) return;
      var sec = sections[s];
      if (!inView(sec)) {
        setStatus("Scroll down to keep building · " + s + " of " + sections.length + " built");
        await waitForView(sec, myRun);
        if (myRun !== run) return;
      }
      setStatus("Building " + sec.getAttribute("data-build") + " · " + (s + 1) + " of " + sections.length);
      bar.style.width = ((s + 0.5) / sections.length * 100) + "%";
      var jobs = {};
      $$("[data-b]", sec).forEach(function (el) {
        var m = el.getAttribute("data-who");
        (jobs[m] = jobs[m] || []).push(el);
      });
      // Every mate works its own list; the mates work at the same time.
      await Promise.all(Object.keys(jobs).map(async function (m, k) {
        await sleep(k * 60 * PACE);
        for (var j = 0; j < jobs[m].length; j++) await buildOne(m, jobs[m][j], myRun);
        say(m);
      }));
      var heading = $("h1, h2", sec);
      if (heading && s % 3 === 0) await review(heading, myRun);
    }
    if (myRun !== run) return;
    bar.style.width = "100%";
    setStatus("Done. Heading back to their desks.");
    await goHome(myRun);
    if (myRun !== run) return;
    finish(Math.round((performance.now() - started) / 1000));
  }

  function finish(seconds) {
    playing = false;
    root.classList.remove("building");
    $$("[data-b]").forEach(function (el) { el.classList.remove("is-built", "arrive", "wipe"); });
    desk.classList.add("done");
    document.dispatchEvent(new Event("heymate:built"));
    label.textContent = "Watch again";
    setStatus(seconds ? "Built in " + seconds + " seconds. Back at their desks." : "Milo, Tide, Peach and Nova built this page.");
    clearTimeout(finish.t);
    finish.t = setTimeout(function () { if (!playing) desk.classList.remove("done"); }, 7000);
  }

  function skip() {
    run++;
    MATES.forEach(function (m) {
      say(m);
      cursors[m].classList.remove("on");
      seats[m].classList.remove("away");
      seats[m].classList.add("home");
    });
    finish(0);
    setStatus("Skipped ahead. The mates are back at their desks.");
  }

  $$("[data-play]").forEach(function (btn) {
    btn.addEventListener("click", function () { playing ? skip() : play(); });
  });
  addEventListener("keydown", function (e) { if (e.key === "Escape" && playing) skip(); });
})();
