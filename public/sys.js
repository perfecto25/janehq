// Metrics page, System section: cards for the agent's kernel counters and gauges
// (interrupts, clock, paging, disk, TCP/UDP/ICMP, file descriptors, OOM kills,
// temperatures), drawn with uPlot from the #sys-data JSON the server embeds.
// Counter series are per-second rates; `g:` series are gauge averages. A card
// whose series have no data in the range is left out.
(function () {
  var dataEl = document.getElementById("sys-data");
  var root = document.getElementById("sys-root");
  if (!dataEl || !root || typeof uPlot === "undefined" || !window.JaneChart) return;
  var data = JSON.parse(dataEl.textContent);
  var S = data.series;
  var K = window.JaneChart;
  var CHART_HEIGHT = 200;
  var PALETTE = ["#22c55e", "#f97316", "#00d4ff", "#ef4444", "#a855f7", "#eab308", "#ec4899", "#14b8a6", "#84cc16", "#f43f5e", "#6366f1", "#fb923c"];

  // [id, title, unit, [[label, series name], ...], options]. `signed` lets the y axis go below 0.
  var SECTIONS = [
    ["CPU and kernel", [
      ["intr", "CPU Interrupts", "irq/s", [["interrupts", "cpu.interrupts"]]],
      ["ctx", "Context Switches", "switches/s", [["context switches", "cpu.context_switches"]]],
    ]],
    ["Clock", [
      ["clock", "Clock Offset", "µs", [["offset", "g:clock.offset_us"]], { signed: true }],
    ]],
    ["Memory paging", [
      ["paging", "Paging I/O", "KB/s", [["paged in", "vm.pgpgin"], ["paged out", "vm.pgpgout"]]],
      ["swap", "Swap I/O", "pages/s", [["swapped in", "vm.pswpin"], ["swapped out", "vm.pswpout"]]],
      ["faults", "Page Faults", "faults/s", [["minor+major", "vm.pgfault"], ["major", "vm.pgmajfault"]]],
    ]],
    ["Disk I/O", [
      ["disk_bytes", "Disk Throughput", "B/s", [["read", "disk.read_bytes"], ["write", "disk.write_bytes"]]],
      ["disk_ops", "Disk Operations", "IOPS", [["reads", "disk.reads"], ["writes", "disk.writes"]]],
    ]],
    ["IPv4 TCP", [
      ["tcp_conn", "TCP Connections", "connections", [["established", "g:tcp.curr_estab"]]],
      ["tcp_opens", "TCP Connection Opens", "opens/s", [["active (outgoing)", "tcp.active_opens"], ["passive (incoming)", "tcp.passive_opens"]]],
      ["tcp_segs", "TCP Packets", "segments/s", [["received", "tcp.in_segs"], ["sent", "tcp.out_segs"], ["retransmitted", "tcp.retrans_segs"]]],
      ["tcp_err", "TCP Errors", "errors/s", [["bad segments in", "tcp.in_errs"], ["checksum errors", "tcp.in_csum_errors"], ["resets sent", "tcp.out_rsts"], ["established resets", "tcp.estab_resets"]]],
      ["tcp_hs", "TCP Handshake Issues", "events/s", [["failed attempts", "tcp.attempt_fails"], ["listen overflows", "tcp.listen_overflows"], ["listen drops", "tcp.listen_drops"], ["SYN retransmits", "tcp.syn_retrans"], ["timeouts", "tcp.timeouts"]]],
      ["tcp_ofo", "TCP Out-of-order Queue", "packets/s", [["queued", "tcp.ofo_queue"], ["dropped", "tcp.ofo_drop"], ["merged", "tcp.ofo_merge"]]],
    ]],
    ["IPv4 UDP", [
      ["udp_pkts", "UDP Packets", "datagrams/s", [["received", "udp.in_datagrams"], ["sent", "udp.out_datagrams"]]],
      ["udp_err", "UDP Errors", "errors/s", [["receive errors", "udp.in_errors"], ["no listener", "udp.no_ports"], ["rcvbuf errors", "udp.rcvbuf_errors"], ["sndbuf errors", "udp.sndbuf_errors"], ["checksum errors", "udp.in_csum_errors"]]],
    ]],
    ["IPv4 ICMP", [
      ["icmp_pkts", "ICMP Packets", "messages/s", [["received", "icmp.in_msgs"], ["sent", "icmp.out_msgs"]]],
      ["icmp_err", "ICMP Errors", "errors/s", [["receive errors", "icmp.in_errors"], ["send errors", "icmp.out_errors"], ["checksum errors", "icmp.in_csum_errors"], ["unreachable in", "icmp.in_dest_unreachs"], ["unreachable out", "icmp.out_dest_unreachs"]]],
    ]],
    ["Resources", [
      ["fds", "Open File Descriptors", "fds", [["open", "g:fd.open"], ["limit", "g:fd.max"]]],
      ["oom", "OOM Kills", "kills/s", [["killed", "vm.oom_kill"]]],
    ]],
    ["Temperatures", [
      ["temps", "Sensor Temperatures", "°C", "temps"],
    ]],
  ];

  function hasData(col) { return col && col.some(function (v) { return v != null; }); }

  function dimsFor(spec) {
    if (spec === "temps") {
      return Object.keys(S).filter(function (k) { return k.indexOf("g:temp.") === 0 && hasData(S[k]); }).sort().map(function (k) {
        return [k.slice("g:temp.".length).replace(".", " · "), k];
      });
    }
    return spec.filter(function (d) { return hasData(S[d[1]]); });
  }

  function stats(col) {
    var vals = col.filter(function (v) { return v != null; });
    var sum = vals.reduce(function (a, b) { return a + b; }, 0);
    return { cur: vals[vals.length - 1], avg: sum / vals.length, max: Math.max.apply(null, vals), min: Math.min.apply(null, vals) };
  }

  function stat(label, val, unit, color) {
    return '<div class="stat"><div class="stat-label">' + label + "</div>" +
      '<div class="stat-value"' + (color ? ' style="color:' + color + '"' : "") + ">" + K.fmtNum(val) +
      "<small> " + unit + "</small></div></div>";
  }

  var plots = [];
  SECTIONS.forEach(function (sec) {
    var cards = [];
    sec[1].forEach(function (c) {
      var dims = dimsFor(c[3]);
      if (!dims.length) return;
      cards.push({ id: c[0], title: c[1], unit: c[2], dims: dims, opts: c[4] || {} });
    });
    if (!cards.length) return;

    var h = document.createElement("h3");
    h.className = "sys-heading";
    h.textContent = sec[0];
    root.appendChild(h);
    var grid = document.createElement("div");
    grid.className = "net-grid";
    root.appendChild(grid);

    cards.forEach(function (c) {
      var colors = c.dims.map(function (_, i) { return PALETTE[i % PALETTE.length]; });
      var card = document.createElement("section");
      card.className = "ocard";
      card.dataset.sysChart = c.id;
      card.innerHTML = '<div class="ocard-header"><span class="ocard-title">' + c.title + '</span>' +
        '<span class="ocard-sub">' + (c.dims.length > 1 ? c.dims.length + " series" : c.dims[0][0]) + "</span></div>" +
        '<div class="stat-row"></div><div class="ochart-wrap"></div>';
      grid.appendChild(card);
      var st = stats(S[c.dims[0][1]]);
      card.querySelector(".stat-row").innerHTML = c.opts.signed
        ? stat("Current", st.cur, c.unit, colors[0]) + stat("Min", st.min, c.unit, null) + stat("Max", st.max, c.unit, K.YELLOW)
        : stat("Current", st.cur, c.unit, colors[0]) + stat("Avg", st.avg, c.unit, null) + stat("Max", st.max, c.unit, K.YELLOW);
      var wrap = card.querySelector(".ochart-wrap");
      var opts = {
        width: wrap.clientWidth || 500,
        height: CHART_HEIGHT,
        series: [{}].concat(c.dims.map(function (d, i) {
          return { label: d[0], stroke: colors[i], width: 1.5, points: { show: false } };
        })),
        axes: [
          { stroke: K.MUTED, ticks: { stroke: K.BORDER }, grid: { stroke: K.BORDER }, values: K.fmtTime },
          { stroke: K.MUTED, ticks: { stroke: K.BORDER }, grid: { stroke: K.BORDER }, size: K.yAxisSize, values: K.fmtYTicks(c.unit) },
        ],
        scales: {
          x: { time: true, range: [data.from, data.to] },
          y: { range: function (u, min, max) {
            if (c.opts.signed) { var m = Math.max(Math.abs(min), Math.abs(max), 1); return [-m, m]; }
            return [0, max > 0 ? max : 1];
          } },
        },
        plugins: [K.tooltipPlugin(c.unit, colors)],
        cursor: { stroke: "#ffffff33" },
        legend: { show: true },
        tzDate: function (ts) { return uPlot.tzDate(new Date(ts * 1e3), "Etc/UTC"); },
        padding: [10, 10, 0, 0],
      };
      plots.push({ u: new uPlot(opts, [data.times].concat(c.dims.map(function (d) { return S[d[1]]; })), wrap), wrap: wrap });
    });
  });

  var resizeTimer = null;
  window.addEventListener("resize", function () {
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () {
      plots.forEach(function (p) { p.u.setSize({ width: p.wrap.clientWidth, height: CHART_HEIGHT }); });
    }, 100);
  });
})();
