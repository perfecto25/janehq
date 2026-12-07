// Metrics page, Network section: odash-style cards (ported from
// netdata-odash/public/app.js) drawn with uPlot from the #net-data JSON the
// server embeds. Times are UTC, like the rest of the page. Axis and grid
// colours come from the theme's CSS variables; series colours are odash's.
(function () {
  var dataEl = document.getElementById("net-data");
  if (!dataEl || typeof uPlot === "undefined") return;
  var data = JSON.parse(dataEl.textContent);
  var S = data.series;

  // Chart definitions, as in odash public/charts/net_*.js. Netdata reports
  // these per interface; here they are summed unless one interface is picked.
  var CHARTS = {
    net_packets: {
      unit: "packets/s", colors: ["#22c55e", "#f97316", "#00d4ff"],
      dims: [["received", S.rx_packets], ["sent", S.tx_packets], ["multicast", S.rx_multicast]],
    },
    net_errors: {
      unit: "errors/s", colors: ["#ef4444", "#f97316"],
      dims: [["inbound", S.rx_errors], ["outbound", S.tx_errors]],
    },
    net_drops: {
      unit: "drops/s", colors: ["#ef4444", "#f97316"],
      dims: [["inbound", S.rx_dropped], ["outbound", S.tx_dropped]],
    },
  };
  var CHART_HEIGHT = 220;
  var YELLOW = "#eab308";

  function cssVar(name, fallback) {
    var v = getComputedStyle(document.documentElement).getPropertyValue(name).trim();
    return v || fallback;
  }
  var MUTED = cssVar("--muted", "#6b7280");
  var BORDER = cssVar("--border", "#2a2d3a");

  // Adaptive precision: small rates like 0.02/s must not collapse to "0.0",
  // large counts get a K/M/G suffix.
  function fmtNum(v) {
    if (v == null || !isFinite(v)) return "—";
    var a = Math.abs(v);
    if (a === 0) return "0";
    if (a >= 1e9) return (v / 1e9).toFixed(2) + "G";
    if (a >= 1e6) return (v / 1e6).toFixed(2) + "M";
    if (a >= 1e4) return (v / 1e3).toFixed(1) + "K";
    if (a >= 100) return v.toFixed(0);
    if (a >= 10) return v.toFixed(1);
    if (a >= 1) return v.toFixed(2);
    return v.toFixed(Math.min(8, 1 - Math.floor(Math.log10(a))));
  }

  function pad(n) { return n.toString().padStart(2, "0"); }

  function fmtTime(u, vals) {
    var rangeS = (u.scales.x.max || 0) - (u.scales.x.min || 0);
    return vals.map(function (v) {
      if (v == null) return "";
      var d = new Date(v * 1000);
      if (rangeS > 86400) return d.getUTCMonth() + 1 + "/" + d.getUTCDate();
      return pad(d.getUTCHours()) + ":" + pad(d.getUTCMinutes());
    });
  }

  // Y tick labels: a K/M/G suffix from the largest tick, and enough decimals
  // from the tick increment that adjacent labels differ.
  function fmtYTicks(unit) {
    return function (u, splits, axisIdx, space, incr) {
      var maxAbs = Math.max.apply(null, [0].concat(splits.map(function (v) { return Math.abs(v || 0); })));
      var ds = maxAbs >= 1e9 ? [1e9, "G"] : maxAbs >= 1e6 ? [1e6, "M"] : maxAbs >= 1e4 ? [1e3, "K"] : [1, ""];
      var step = (incr || maxAbs || 1) / ds[0];
      var dp = 0;
      while (dp < 8 && Math.abs(Math.round(step * Math.pow(10, dp)) - step * Math.pow(10, dp)) > 1e-6 * Math.pow(10, dp)) dp++;
      return splits.map(function (v) {
        return v == null ? "" : v === 0 ? "0 " + unit : (v / ds[0]).toFixed(dp) + ds[1] + " " + unit;
      });
    };
  }

  // Size the Y axis to its widest label so labels are never clipped.
  function yAxisSize(u, values, axisIdx, cycleNum) {
    var axis = u.axes[axisIdx];
    if (cycleNum > 1) return axis._size;
    var size = axis.ticks.size + axis.gap;
    var longest = (values || []).reduce(function (acc, v) { return v.length > acc.length ? v : acc; }, "");
    if (longest !== "") {
      u.ctx.font = axis.font[0];
      size += u.ctx.measureText(longest).width / (window.devicePixelRatio || 1);
    }
    return Math.ceil(size) + 4;
  }

  function tooltipPlugin(unit, colors) {
    var tip = null;
    return {
      hooks: {
        init: function (u) {
          tip = document.createElement("div");
          tip.className = "ochart-tip";
          document.body.appendChild(tip);
          u.over.addEventListener("mousemove", function (e) {
            var idx = u.cursor.idx;
            if (idx == null) { tip.style.display = "none"; return; }
            var d = new Date(u.data[0][idx] * 1000);
            var html = '<div class="ochart-tip-time">' + d.toISOString().slice(0, 10) + " " +
              pad(d.getUTCHours()) + ":" + pad(d.getUTCMinutes()) + " UTC</div>";
            u.series.slice(1).forEach(function (s, i) {
              html += '<div class="ochart-tip-row"><span class="ochart-tip-key" style="background:' + colors[i] + '"></span>' +
                '<span class="ochart-tip-label">' + s.label + "</span>" +
                '<span class="ochart-tip-val">' + fmtNum(u.data[i + 1][idx]) + "</span>" +
                '<span class="ochart-tip-unit">' + unit + "</span></div>";
            });
            tip.innerHTML = html;
            tip.style.display = "block";
            var tx = e.clientX + 14;
            if (tx + tip.offsetWidth > window.innerWidth - 8) tx = e.clientX - tip.offsetWidth - 14;
            var ty = e.clientY - 10;
            if (ty + tip.offsetHeight > window.innerHeight - 8) ty = e.clientY - tip.offsetHeight - 4;
            tip.style.left = tx + "px";
            tip.style.top = ty + "px";
          });
          u.over.addEventListener("mouseleave", function () { tip.style.display = "none"; });
        },
        destroy: function () { if (tip && tip.parentNode) tip.parentNode.removeChild(tip); },
      },
    };
  }

  function computeStats(s) {
    var vals = s.filter(function (v) { return v != null; });
    if (!vals.length) return { cur: 0, avg: 0, max: 0 };
    var cur = vals[vals.length - 1];
    var avg = vals.reduce(function (a, b) { return a + b; }, 0) / vals.length;
    return { cur: cur, avg: avg, max: Math.max.apply(null, vals) };
  }

  function stat(label, val, unit, color) {
    return '<div class="stat"><div class="stat-label">' + label + "</div>" +
      '<div class="stat-value"' + (color ? ' style="color:' + color + '"' : "") + ">" + fmtNum(val) +
      "<small> " + unit + "</small></div></div>";
  }

  var plots = [];
  document.querySelectorAll("[data-net-chart]").forEach(function (card) {
    var def = CHARTS[card.dataset.netChart];
    var wrap = card.querySelector(".ochart-wrap");
    // Stats follow the first dimension, as in odash.
    var st = computeStats(def.dims[0][1]);
    card.querySelector(".stat-row").innerHTML =
      stat("Current", st.cur, def.unit, def.colors[0]) + stat("Avg", st.avg, def.unit, null) + stat("Max", st.max, def.unit, YELLOW);

    var opts = {
      width: wrap.clientWidth || 500,
      height: CHART_HEIGHT,
      series: [{}].concat(def.dims.map(function (d, i) {
        return { label: d[0], stroke: def.colors[i], width: 1.5, points: { show: false } };
      })),
      axes: [
        { stroke: MUTED, ticks: { stroke: BORDER }, grid: { stroke: BORDER }, values: fmtTime },
        { stroke: MUTED, ticks: { stroke: BORDER }, grid: { stroke: BORDER }, size: yAxisSize, values: fmtYTicks(def.unit) },
      ],
      scales: { x: { time: true, range: [data.from, data.to] }, y: { range: function (u, min, max) { return [0, max > 0 ? max : 1]; } } },
      plugins: [tooltipPlugin(def.unit, def.colors)],
      cursor: { stroke: "#ffffff33" },
      legend: { show: true },
      // Place ticks on UTC boundaries (labels are formatted in UTC above).
      tzDate: function (ts) { return uPlot.tzDate(new Date(ts * 1e3), "Etc/UTC"); },
      padding: [10, 10, 0, 0],
    };
    plots.push({ u: new uPlot(opts, [data.times].concat(def.dims.map(function (d) { return d[1]; })), wrap), wrap: wrap });
  });

  // uPlot sizes its canvas in pixels: refit when the cards change width.
  var resizeTimer = null;
  window.addEventListener("resize", function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      plots.forEach(function (p) { p.u.setSize({ width: p.wrap.clientWidth, height: CHART_HEIGHT }); });
    }, 100);
  });

  // ── Gauges (odash drawGauge): current value against a round maximum taken
  //    from the peak of the charted range.
  function niceMax(val) {
    if (val <= 0) return 1;
    var mag = Math.pow(10, Math.floor(Math.log10(val)));
    var n = val / mag;
    return (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * mag;
  }

  function seriesPeak(key) {
    var cols = key === "errors" ? [S.rx_errors, S.tx_errors] : key === "drops" ? [S.rx_dropped, S.tx_dropped] : [S[key]];
    var peak = 0;
    (data.times || []).forEach(function (_, i) {
      var sum = 0;
      cols.forEach(function (c) { sum += (c && c[i]) || 0; });
      if (sum > peak) peak = sum;
    });
    return peak;
  }

  function drawGauge(canvas, value, max, color) {
    var dpr = window.devicePixelRatio || 1;
    var W = canvas.clientWidth || 110, H = canvas.clientHeight || 74;
    canvas.width = Math.round(W * dpr);
    canvas.height = Math.round(H * dpr);
    var ctx = canvas.getContext("2d");
    ctx.scale(dpr, dpr);
    var cx = W / 2, cy = H * 0.66, r = Math.min(W * 0.38, H * 0.56);
    var start = Math.PI * 5 / 6, sweep = Math.PI * 4 / 3;
    var ratio = max > 0 ? Math.min(1, Math.max(0, value / max)) : 0;
    ctx.lineCap = "round";
    ctx.lineWidth = r * 0.24;
    ctx.beginPath();
    ctx.arc(cx, cy, r, start, start + sweep, false);
    ctx.strokeStyle = BORDER;
    ctx.stroke();
    if (ratio > 0.005) {
      ctx.beginPath();
      ctx.arc(cx, cy, r, start, start + ratio * sweep, false);
      ctx.strokeStyle = color;
      ctx.stroke();
    }
  }

  document.querySelectorAll(".gauge-card[data-value]").forEach(function (card) {
    var val = parseFloat(card.dataset.value) || 0;
    var max = niceMax(Math.max(val, seriesPeak(card.dataset.key) * parseFloat(card.dataset.scale)));
    drawGauge(card.querySelector("canvas"), val, max, card.dataset.color);
    var dp = val >= 100 ? 0 : val >= 10 ? 1 : 2;
    card.querySelector(".gauge-val").innerHTML = val.toFixed(dp) + "<small> " + card.dataset.unit + "</small>";
  });
})();
