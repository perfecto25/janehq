// Shared uPlot helpers for the Metrics page (net.js, sys.js): number and time
// formatting, theme colours, axis sizing and the hover tooltip. Times are UTC.
(function () {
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

  window.JaneChart = {
    YELLOW: YELLOW, MUTED: MUTED, BORDER: BORDER,
    pad: pad, fmtNum: fmtNum, fmtTime: fmtTime, fmtYTicks: fmtYTicks, yAxisSize: yAxisSize, tooltipPlugin: tooltipPlugin,
  };
})();
