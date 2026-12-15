// Metrics page: floating table of contents listing every chart/section.
// Built client-side after load because net.js / sys.js create their cards in
// the browser. Fixed to the viewport, so it stays in view while scrolling; the
// entry for the section currently under the top of the page is highlighted.
(function () {
  if (!document.querySelector(".metrics-form")) return;

  function build() {
    var root = document.querySelector("main") || document.body;
    var nodes = root.querySelectorAll(
      ".chart-card > h2, .net-heading, .sys-heading, .ocard-title");
    var items = [], group = false, n = 0;
    nodes.forEach(function (h) {
      var cls = h.classList;
      var kind, target = h;
      if (cls.contains("net-heading")) { kind = "group"; group = true; }
      else if (cls.contains("sys-heading")) { kind = "subgroup"; group = true; }
      else if (cls.contains("ocard-title")) { kind = "sub"; target = h.closest(".ocard") || h; }
      else { kind = "item"; target = h.parentNode; group = false; }
      var label = h.cloneNode(true);
      label.querySelectorAll(".muted, .key").forEach(function (e) { e.remove(); });
      var text = label.textContent.replace(/\s+/g, " ").trim();
      if (!text) return;
      if (!target.id) target.id = "toc-" + (++n);
      target.style.scrollMarginTop = "4.5rem";
      items.push({ kind: kind, text: text, target: target });
    });
    if (items.length < 2) return;

    var nav = document.createElement("nav");
    nav.className = "toc";
    nav.setAttribute("aria-label", "Charts on this page");
    nav.innerHTML = '<button type="button" class="toc-toggle" aria-expanded="false">Contents</button>' +
      '<div class="toc-panel"><div class="toc-title">On this page</div><ul></ul></div>';
    var ul = nav.querySelector("ul");
    items.forEach(function (it) {
      var li = document.createElement("li");
      li.className = "toc-" + it.kind;
      var a = document.createElement("a");
      a.href = "#" + it.target.id;
      a.textContent = it.text;
      a.addEventListener("click", function (e) {
        e.preventDefault();
        it.target.scrollIntoView({ behavior: "smooth", block: "start" });
        if (history.replaceState) history.replaceState(null, "", "#" + it.target.id);
        nav.classList.remove("open");
      });
      li.appendChild(a);
      ul.appendChild(li);
      it.link = a;
    });
    document.body.appendChild(nav);

    var toggle = nav.querySelector(".toc-toggle");
    toggle.addEventListener("click", function () {
      var open = nav.classList.toggle("open");
      toggle.setAttribute("aria-expanded", open ? "true" : "false");
    });

    // Highlight the last entry whose top has scrolled past the top margin.
    var ticking = false, current = null;
    function update() {
      ticking = false;
      var active = items[0];
      items.forEach(function (it) {
        if (it.target.getBoundingClientRect().top <= 120) active = it;
      });
      if (window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 4) {
        active = items[items.length - 1];
      }
      if (active === current) return;
      if (current) current.link.classList.remove("active");
      current = active;
      current.link.classList.add("active");
      // keep the active entry visible inside a scrolling panel
      var panel = nav.querySelector(".toc-panel"), li = current.link.parentNode;
      if (li.offsetTop < panel.scrollTop + 24 || li.offsetTop + li.offsetHeight > panel.scrollTop + panel.clientHeight) {
        panel.scrollTop = li.offsetTop - panel.clientHeight / 2;
      }
    }
    window.addEventListener("scroll", function () {
      if (!ticking) { ticking = true; requestAnimationFrame(update); }
    }, { passive: true });
    window.addEventListener("resize", update);
    update();
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", build);
  else build();
})();
