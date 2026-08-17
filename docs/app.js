/* SQL Product Analytics Warehouse -- dashboard renderer.
 *
 * No framework, no chart library, no build step. Everything below reads
 * docs/data/warehouse.json, which is written by analytics/export_web.py from the
 * warehouse itself. This file draws; it does not compute metrics.
 */

const SVG_NS = "http://www.w3.org/2000/svg";

/* Validated dark-mode steps of the reference palette. Slot order is the
 * colourblind-safety mechanism, so these are assigned by role and never cycled. */
const C = {
  s1: "#3987e5", s2: "#d95926", s3: "#199e70", s4: "#c98500",
  s5: "#d55181", s7: "#9085e9", s8: "#e66767",
  seq: ["#0d366b", "#184f95", "#256abf", "#3987e5", "#6da7ec", "#9ec5f4", "#cde2fb"],
  ordinal: ["#cde2fb", "#9ec5f4", "#6da7ec", "#3987e5", "#184f95"],
  ink: "#ffffff", ink2: "#c3c2b7", muted: "#898781",
  grid: "#2c2c2a", axis: "#383835", surface: "#1a1a19",
  good: "#0ca30c", warning: "#fab219", critical: "#d03b3b",
};

const LAYER_COLOR = {
  raw: C.muted, staging: C.s1, core: C.s2, analytics: C.s3,
};

/* MRR movement types. Ordering validated against the adjacent-pair gates:
 * worst pair is yellow/aqua at CVD dE 8.4, normal-vision 19.8. */
const MRR_PARTS = [
  { key: "new_usd",          label: "New",          color: C.s1, sign: +1 },
  { key: "expansion_usd",    label: "Expansion",    color: C.s3, sign: +1 },
  { key: "reactivation_usd", label: "Reactivation", color: C.s4, sign: +1 },
  { key: "contraction_usd",  label: "Contraction",  color: C.s7, sign: -1 },
  { key: "churn_usd",        label: "Churn",        color: C.s8, sign: -1 },
];

// ---------------------------------------------------------------- utilities

const $ = (sel) => document.querySelector(sel);

function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === "class") node.className = v;
    else if (k === "html") node.innerHTML = v;
    else if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
    else if (v !== null && v !== undefined) node.setAttribute(k, v);
  }
  for (const c of children.flat()) {
    if (c === null || c === undefined) continue;
    node.append(c.nodeType ? c : document.createTextNode(String(c)));
  }
  return node;
}

function s(tag, attrs = {}, ...children) {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === null || v === undefined) continue;
    if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
    else node.setAttribute(k, v);
  }
  for (const c of children.flat()) {
    if (c === null || c === undefined) continue;
    node.append(c.nodeType ? c : document.createTextNode(String(c)));
  }
  return node;
}

const nf = (n, d = 0) =>
  n === null || n === undefined ? "—"
    : Number(n).toLocaleString("en-US", { minimumFractionDigits: d, maximumFractionDigits: d });

const usd = (n, d = 0) => (n === null || n === undefined ? "—" : "$" + nf(n, d));

function compact(n) {
  const a = Math.abs(n);
  if (a >= 1e6) return (n / 1e6).toFixed(a >= 1e7 ? 0 : 1) + "M";
  if (a >= 1e3) return (n / 1e3).toFixed(a >= 1e4 ? 0 : 1) + "k";
  return nf(n);
}

const monthLabel = (iso) =>
  new Date(iso + "T00:00:00Z").toLocaleDateString("en-US", { month: "short", year: "2-digit", timeZone: "UTC" });

const dayLabel = (iso) =>
  new Date(iso + "T00:00:00Z").toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });

// ---------------------------------------------------------------- tooltip

const tip = {
  node: null,
  show(html, evt) {
    if (!this.node) this.node = $("#tooltip");
    this.node.innerHTML = html;
    this.node.hidden = false;
    this.move(evt);
  },
  move(evt) {
    if (!this.node || this.node.hidden) return;
    const pad = 14;
    const r = this.node.getBoundingClientRect();
    let x = evt.clientX + pad;
    let y = evt.clientY + pad;
    if (x + r.width > window.innerWidth - 8) x = evt.clientX - r.width - pad;
    if (y + r.height > window.innerHeight - 8) y = evt.clientY - r.height - pad;
    this.node.style.left = x + "px";
    this.node.style.top = y + "px";
  },
  hide() { if (this.node) this.node.hidden = true; },
};

function ttRows(title, rows) {
  return `<div class="tt-title">${title}</div>` +
    rows.map(([k, v]) => `<div class="tt-row"><span>${k}</span><b>${v}</b></div>`).join("");
}

function hoverable(node, html) {
  node.addEventListener("mouseenter", (e) => tip.show(html, e));
  node.addEventListener("mousemove", (e) => tip.move(e));
  node.addEventListener("mouseleave", () => tip.hide());
  return node;
}

// ---------------------------------------------------------------- scales

const linear = (d0, d1, r0, r1) => (v) =>
  d1 === d0 ? r0 : r0 + ((v - d0) / (d1 - d0)) * (r1 - r0);

function niceTicks(min, max, count = 5) {
  if (min === max) return [min];
  const span = max - min;
  const step0 = span / count;
  const mag = Math.pow(10, Math.floor(Math.log10(step0)));
  const norm = step0 / mag;
  const step = (norm >= 7.5 ? 10 : norm >= 3.5 ? 5 : norm >= 1.5 ? 2 : 1) * mag;
  const out = [];
  for (let v = Math.ceil(min / step) * step; v <= max + step * 1e-9; v += step) out.push(Number(v.toFixed(10)));
  return out;
}

function legend(items) {
  return el("div", { class: "chart-legend" },
    items.map(([label, color]) =>
      el("span", { class: "legend-item" },
        el("span", { class: "legend-swatch", style: `background:${color}` }), label)));
}

// ================================================================ sections

function renderHero(d) {
  const h = d.headline;
  const stats = [
    [compact(h.events), "events modelled"],
    [nf(h.users), "users"],
    [compact(h.sessions), "sessions"],
    [`${d.meta.model_count}`, "SQL models"],
    [`${d.test_summary.passed}/${d.test_summary.total}`, "tests passing"],
    [usd(h.latest_mrr_usd), "MRR, final month"],
  ];
  $("#hero-stats").replaceChildren(...stats.map(([v, l]) =>
    el("div", { class: "hero-stat" },
      el("span", { class: "value" }, v),
      el("span", { class: "label" }, l))));

  $("#hero-note").textContent =
    `${h.first_date} to ${h.last_date} of simulated product history on ${d.meta.engine}. ` +
    `The whole warehouse rebuilds from raw in ${(d.run.total_ms / 1000).toFixed(1)}s, ` +
    `and every figure below is regenerated by that same command.`;

  $("#footer-meta").textContent =
    `Exported ${d.generated_at} · ${d.meta.engine} · Python ${d.meta.python} · ` +
    `seed ${d.meta.random_seed} · ${d.meta.database_mb} MB warehouse.`;
}

// ---------------------------------------------------------------- lineage

function renderLineage(d) {
  const nodes = d.lineage.nodes;
  const byName = new Map(nodes.map((n) => [n.name, n]));
  const sources = [...new Set(nodes.flatMap((n) => n.sources))].sort();

  const depth = new Map(sources.map((sname) => [sname, 0]));
  const resolve = (name) => {
    if (depth.has(name)) return depth.get(name);
    const node = byName.get(name);
    const parents = [...node.depends_on, ...node.sources];
    const value = parents.length ? 1 + Math.max(...parents.map(resolve)) : 1;
    depth.set(name, value);
    return value;
  };
  nodes.forEach((n) => resolve(n.name));

  const columns = new Map();
  for (const [name, dep] of depth) {
    if (!columns.has(dep)) columns.set(dep, []);
    columns.get(dep).push(name);
  }
  [...columns.values()].forEach((col) => col.sort());

  const NW = 168, NH = 26, GAPX = 62, GAPY = 11, PAD = 14;
  const maxDepth = Math.max(...columns.keys());
  const maxRows = Math.max(...[...columns.values()].map((c) => c.length));
  const width = PAD * 2 + (maxDepth + 1) * NW + maxDepth * GAPX;
  const height = PAD * 2 + maxRows * (NH + GAPY);

  const pos = new Map();
  for (const [dep, col] of columns) {
    const offset = (maxRows - col.length) * (NH + GAPY) / 2;
    col.forEach((name, i) => {
      pos.set(name, { x: PAD + dep * (NW + GAPX), y: PAD + offset + i * (NH + GAPY) });
    });
  }

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width, height, role: "img",
    "aria-label": "Model dependency graph" });

  const edgeLayer = s("g");
  const nodeLayer = s("g");
  const edges = [];

  for (const n of nodes) {
    for (const parent of [...n.depends_on, ...n.sources]) {
      const a = pos.get(parent), b = pos.get(n.name);
      if (!a || !b) continue;
      const x1 = a.x + NW, y1 = a.y + NH / 2, x2 = b.x, y2 = b.y + NH / 2;
      const mx = (x1 + x2) / 2;
      const path = s("path", {
        class: "edge",
        d: `M${x1},${y1} C${mx},${y1} ${mx},${y2} ${x2},${y2}`,
      });
      edges.push({ path, from: parent, to: n.name });
      edgeLayer.append(path);
    }
  }

  const drawNode = (name, layer, meta) => {
    const p = pos.get(name);
    const color = LAYER_COLOR[layer] || C.muted;
    const g = s("g", { class: "node" });
    const rect = s("rect", {
      x: p.x, y: p.y, width: NW, height: NH, rx: 6,
      fill: C.surface, stroke: color, "stroke-width": 1.5,
    });
    const bar = s("rect", { x: p.x, y: p.y, width: 3.5, height: NH, rx: 2, fill: color });
    const label = s("text", { x: p.x + 11, y: p.y + NH / 2 + 3.6 }, name);
    g.append(rect, bar, label);

    g.addEventListener("mouseenter", (e) => {
      edges.forEach((edge) => {
        const hot = edge.from === name || edge.to === name;
        edge.path.classList.toggle("hot", hot);
        edge.path.classList.toggle("dim", !hot);
      });
      tip.show(meta, e);
    });
    g.addEventListener("mousemove", (e) => tip.move(e));
    g.addEventListener("mouseleave", () => {
      edges.forEach((edge) => edge.path.classList.remove("hot", "dim"));
      tip.hide();
    });
    g.addEventListener("click", () => selectSql(name));
    nodeLayer.append(g);
  };

  sources.forEach((name) =>
    drawNode(name, "raw", ttRows(name, [["layer", "raw source"], ["role", "landed by upstream"]])));

  nodes.forEach((n) =>
    drawNode(n.name, n.layer, ttRows(n.name, [
      ["layer", n.layer],
      ["materialised", n.materialized],
      ["upstream", n.depends_on.length + n.sources.length],
      ["lines of SQL", n.sloc],
    ]) + `<div class="tt-row" style="margin-top:6px"><span>${n.description || ""}</span></div>`));

  svg.append(edgeLayer, nodeLayer);
  $("#lineage").replaceChildren(svg);

  $("#lineage-legend").replaceChildren(
    ...Object.entries({ raw: "raw source", staging: "staging", core: "core (dim / fct)", analytics: "analytics mart" })
      .map(([k, label]) =>
        el("span", { class: "legend-item" },
          el("span", { class: "legend-swatch", style: `background:${LAYER_COLOR[k]}` }), label)),
    el("span", { class: "legend-item", style: `color:${C.muted}` }, "hover a model to trace its edges · click to read its SQL"));
}

// ---------------------------------------------------------------- run chart

function renderRunChart(d) {
  const models = [...d.run.models].sort((a, b) => b.duration_ms - a.duration_ms);
  const critical = new Set(d.run.critical_path);
  const max = Math.max(...models.map((m) => m.duration_ms));

  const rowH = 21, padL = 176, padR = 58, padT = 8, padB = 26;
  const width = 560, height = padT + models.length * rowH + padB;
  const x = linear(0, max, 0, width - padL - padR);

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
    preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": "Build time by model" });

  niceTicks(0, max, 4).forEach((t) => {
    svg.append(
      s("line", { class: "gridline", x1: padL + x(t), x2: padL + x(t), y1: padT, y2: padT + models.length * rowH }),
      s("text", { class: "axis-label", x: padL + x(t), y: height - 10, "text-anchor": "middle" }, `${t} ms`));
  });

  models.forEach((m, i) => {
    const y = padT + i * rowH;
    const w = Math.max(x(m.duration_ms), 2);
    const isCritical = critical.has(m.model);
    const bar = s("rect", {
      x: padL, y: y + 3, width: w, height: rowH - 8, rx: 4,
      fill: isCritical ? C.s1 : "#2f4f70",
    });
    hoverable(bar, ttRows(m.model, [
      ["duration", `${nf(m.duration_ms, 1)} ms`],
      ["rows", nf(m.rows_after)],
      ["materialised", m.materialization],
      ["on critical path", isCritical ? "yes" : "no"],
    ]));
    svg.append(
      s("text", { class: "axis-label", x: padL - 9, y: y + rowH / 2 + 2, "text-anchor": "end",
        style: `font-family:var(--mono);fill:${isCritical ? C.ink : C.ink2}` }, m.model),
      bar,
      s("text", { class: "value-label", x: padL + w + 7, y: y + rowH / 2 + 3 }, nf(m.duration_ms, 0)));
  });

  $("#run-chart").replaceChildren(
    legend([["on the critical path", C.s1], ["off it", "#2f4f70"]]),
    svg,
    el("p", { class: "panel-note", style: "margin-top:14px" },
      `Critical path: ${d.run.critical_path.join(" → ")}. ` +
      `Everything else can only be made faster in parallel with it.`));
}

// ---------------------------------------------------------------- tables list

function renderTables(d) {
  const order = ["raw", "staging", "core", "analytics"];
  const groups = order.map((layer) => [layer, d.tables.filter((t) => t.layer === layer)]);
  const wrap = el("div");
  for (const [layer, rows] of groups) {
    if (!rows.length) continue;
    const total = rows.reduce((a, r) => a + r.rows, 0);
    wrap.append(el("h4", { style: `color:${LAYER_COLOR[layer]}` }, `${layer} · ${nf(total)} rows`));
    const table = el("table");
    table.append(el("tbody", {},
      rows.map((r) => el("tr", {},
        el("td", { class: "mono" }, r.name),
        el("td", {}, nf(r.rows))))));
    wrap.append(table);
  }
  $("#tables-list").replaceChildren(wrap);
}

// ---------------------------------------------------------------- tests

function renderTests(d) {
  const sum = d.test_summary;
  $("#test-summary").replaceChildren(
    ...[
      [sum.total, "assertions", C.ink],
      [sum.passed, "passing", C.good],
      [sum.warned, "warnings", C.warning],
      [sum.failed, "failing the build", sum.failed ? C.critical : C.ink],
    ].map(([v, l, color]) =>
      el("div", { class: "summary-card" },
        el("span", { class: "value", style: `color:${color}` }, nf(v)),
        el("span", { class: "label" }, l))));

  $("#test-grid").replaceChildren(...d.tests.map((t) => {
    const cls = t.status === "pass" ? "pass" : t.status === "warn" ? "warn" : "fail";
    const word = t.status === "pass" ? "pass" : t.status === "warn" ? "warn" : "fail";
    return el("div", { class: "test-row" },
      el("span", { class: `status ${cls}` }, el("span", { class: "dot" }), word),
      el("div", {},
        el("div", { class: "test-name" }, t.test_name),
        el("p", { class: "test-desc" }, t.description)),
      el("span", { class: "test-ms" }, `${nf(t.duration_ms, 1)} ms`));
  }));
}

// ---------------------------------------------------------------- verification

function renderVerification(d) {
  const wrap = el("div");
  for (const v of d.verification) {
    const matches = v.matches === true || v.matches === 1;
    wrap.append(
      el("div", { class: "verify-card" },
        el("div", { class: "verify-side" },
          el("div", { class: "k" }, `${v.model} · incremental run`),
          el("div", { class: "rows" }, `${nf(v.incremental_rows)} rows`),
          el("div", { class: "hash" }, v.incremental_checksum)),
        el("div", { class: "verify-side" },
          el("div", { class: "k" }, `${v.model} · full rebuild`),
          el("div", { class: "rows" }, `${nf(v.full_refresh_rows)} rows`),
          el("div", { class: "hash" }, v.full_refresh_checksum))),
      el("div", { class: "verify-verdict" },
        el("span", { class: `verdict-pill ${matches ? "ok" : "warn"}` },
          matches ? "identical" : "MISMATCH"),
        el("span", {}, matches
          ? "The two content hashes agree, so the cheap path and the expensive path produce the same table. The hash is order-independent: each row is digested on its own and the digests are XOR-folded, so it cannot be fooled by a different row order."
          : "The incremental strategy is not equivalent to a full rebuild.")));
  }
  $("#verification").replaceChildren(wrap);
}

// ---------------------------------------------------------------- retention

function renderCohortHeatmap(d) {
  const rows = d.metrics.cohort_retention;
  const cohorts = [...new Set(rows.map((r) => r.cohort_month))].sort();
  const maxMonth = Math.max(...rows.map((r) => r.month_number));
  const lookup = new Map(rows.map((r) => [`${r.cohort_month}|${r.month_number}`, r]));

  const CW = 38, CH = 25, padL = 76, padT = 34, gap = 2;
  const width = padL + (maxMonth + 1) * CW + 10;
  const height = padT + cohorts.length * CH + 34;

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width, height, role: "img",
    "aria-label": "Cohort retention heatmap" });

  // Sequential encoding: one hue, dark near zero so empty cells recede into the
  // surface. Scaled to a 60% ceiling because month 0 is ~100% by construction
  // and would otherwise flatten every other cell.
  const color = (pct) => {
    const t = Math.min(pct / 60, 1);
    return C.seq[Math.min(C.seq.length - 1, Math.floor(t * C.seq.length))];
  };

  for (let m = 0; m <= maxMonth; m++) {
    svg.append(s("text", { class: "axis-label", x: padL + m * CW + CW / 2, y: padT - 12,
      "text-anchor": "middle" }, m));
  }
  svg.append(s("text", { class: "axis-label", x: padL, y: 13, "text-anchor": "start" },
    "months since signup →"));

  cohorts.forEach((cohort, i) => {
    const y = padT + i * CH;
    const size = rows.find((r) => r.cohort_month === cohort)?.cohort_users ?? 0;
    svg.append(
      s("text", { class: "axis-label", x: padL - 10, y: y + CH / 2 + 3.5, "text-anchor": "end" },
        `${monthLabel(cohort)}`),
      s("text", { class: "axis-label", x: padL - 10, y: y + CH / 2 + 3.5, "text-anchor": "end",
        style: "opacity:0" }, ""));

    for (let m = 0; m <= maxMonth; m++) {
      const cell = lookup.get(`${cohort}|${m}`);
      if (!cell || !cell.is_observable) {
        svg.append(s("rect", {
          x: padL + m * CW, y: y + gap / 2, width: CW - gap, height: CH - gap, rx: 3,
          fill: "none", stroke: C.grid, "stroke-width": 1, "stroke-dasharray": null,
          opacity: cell ? 0.9 : 0.35,
        }));
        continue;
      }
      const rect = s("rect", {
        x: padL + m * CW, y: y + gap / 2, width: CW - gap, height: CH - gap, rx: 3,
        fill: color(cell.retention_pct),
      });
      hoverable(rect, ttRows(`${monthLabel(cohort)} cohort · month ${m}`, [
        ["cohort size", nf(size)],
        ["still active", nf(cell.retained_users)],
        ["retention", `${cell.retention_pct}%`],
      ]));
      svg.append(rect);
      if (cell.retention_pct >= 12) {
        svg.append(s("text", {
          x: padL + m * CW + (CW - gap) / 2, y: y + CH / 2 + 3.4, "text-anchor": "middle",
          style: `font-size:9.5px;fill:${cell.retention_pct > 45 ? "#06172b" : C.ink};font-variant-numeric:tabular-nums;pointer-events:none`,
        }, Math.round(cell.retention_pct)));
      }
    }
  });

  const legendY = padT + cohorts.length * CH + 16;
  C.seq.forEach((hex, i) => {
    svg.append(s("rect", { x: padL + i * 26, y: legendY, width: 24, height: 9, rx: 2, fill: hex }));
  });
  svg.append(
    s("text", { class: "axis-label", x: padL + C.seq.length * 26 + 8, y: legendY + 8 }, "0% → 60%+ retained"),
    s("rect", { x: padL + C.seq.length * 26 + 128, y: legendY, width: 24, height: 9, rx: 2,
      fill: "none", stroke: C.grid }),
    s("text", { class: "axis-label", x: padL + C.seq.length * 26 + 158, y: legendY + 8 }, "not yet observable"));

  $("#cohort-heatmap").replaceChildren(svg);
}

function renderRetentionCurve(d) {
  const rows = d.metrics.retention_curve.filter((r) => r.month_number <= 12);
  const width = 420, height = 230, padL = 44, padR = 16, padT = 14, padB = 34;
  const x = linear(0, Math.max(...rows.map((r) => r.month_number)), padL, width - padR);
  const y = linear(0, 100, height - padB, padT);

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
    preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": "Average retention curve" });

  niceTicks(0, 100, 5).forEach((t) => svg.append(
    s("line", { class: "gridline", x1: padL, x2: width - padR, y1: y(t), y2: y(t) }),
    s("text", { class: "axis-label", x: padL - 8, y: y(t) + 3.5, "text-anchor": "end" }, `${t}%`)));

  rows.forEach((r) => svg.append(
    s("text", { class: "axis-label", x: x(r.month_number), y: height - 12, "text-anchor": "middle" },
      r.month_number)));

  const path = rows.map((r, i) => `${i ? "L" : "M"}${x(r.month_number)},${y(r.retention_pct)}`).join(" ");
  svg.append(s("path", { d: path, fill: "none", stroke: C.s1, "stroke-width": 2,
    "stroke-linejoin": "round", "stroke-linecap": "round" }));

  rows.forEach((r) => {
    const dot = s("circle", { cx: x(r.month_number), cy: y(r.retention_pct), r: 4.5,
      fill: C.s1, stroke: C.surface, "stroke-width": 2 });
    hoverable(dot, ttRows(`Month ${r.month_number}`, [
      ["retention", `${r.retention_pct}%`],
      ["cohorts averaged", nf(r.cohorts_contributing)],
      ["users in scope", nf(r.users_in_scope)],
    ]));
    svg.append(dot);
  });

  $("#retention-curve").replaceChildren(svg);

  const table = el("table", {},
    el("thead", {}, el("tr", {},
      el("th", {}, "Month"), el("th", {}, "Retention"), el("th", {}, "Cohorts"), el("th", {}, "Users"))),
    el("tbody", {}, rows.filter((r) => r.month_number <= 6).map((r) => el("tr", {},
      el("td", {}, r.month_number),
      el("td", {}, `${r.retention_pct}%`),
      el("td", {}, r.cohorts_contributing),
      el("td", {}, nf(r.users_in_scope))))));
  $("#retention-table").replaceChildren(table);
}

// ---------------------------------------------------------------- funnel

function renderFunnel(d) {
  const segments = [...new Set(d.metrics.funnel.map((r) => r.segment))]
    .sort((a, b) => (a === "all" ? -1 : b === "all" ? 1 : a.localeCompare(b)));
  let active = "all";

  const draw = () => {
    const rows = d.metrics.funnel.filter((r) => r.segment === active);
    const max = Math.max(...rows.map((r) => r.sessions_reached));
    const rowH = 54, padL = 132, padR = 172, padT = 6;
    const width = 780, height = padT + rows.length * rowH + 10;
    const x = linear(0, max, 0, width - padL - padR);

    const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
      preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": "Purchase funnel" });

    rows.forEach((r, i) => {
      const y = padT + i * rowH;
      const w = Math.max(x(r.sessions_reached), 3);
      const bar = s("rect", { x: padL, y: y + 6, width: w, height: rowH - 22, rx: 4,
        fill: C.ordinal[i % C.ordinal.length] });
      hoverable(bar, ttRows(r.step_name, [
        ["sessions", nf(r.sessions_reached)],
        ["from previous step", r.step_conversion_pct === null ? "—" : `${r.step_conversion_pct}%`],
        ["from top of funnel", `${r.cumulative_conversion_pct}%`],
        ["lost here", r.sessions_lost === null ? "—" : nf(r.sessions_lost)],
      ]));

      svg.append(
        s("text", { x: padL - 12, y: y + (rowH - 16) / 2 + 2, "text-anchor": "end",
          style: `font-size:12.5px;fill:${C.ink};font-weight:500` }, r.step_name),
        bar,
        s("text", { class: "value-label", x: padL + w + 10, y: y + (rowH - 16) / 2 + 2,
          style: `font-size:12px;fill:${C.ink}` }, nf(r.sessions_reached)),
        s("text", { class: "value-label", x: padL + w + 10, y: y + (rowH - 16) / 2 + 17 },
          `${r.cumulative_conversion_pct}% of top`));

      if (i > 0 && r.step_conversion_pct !== null) {
        svg.append(s("text", {
          class: "axis-label", x: padL + 10, y: y + 2,
          style: `fill:${r.step_conversion_pct < 50 ? C.warning : C.muted};font-size:10.5px`,
        }, `↓ ${r.step_conversion_pct}% continue · ${nf(r.sessions_lost)} sessions drop out`));
      }
    });

    $("#funnel-chart").replaceChildren(svg);
  };

  const chips = segments.map((seg) =>
    el("button", { class: "chip", type: "button", "aria-pressed": String(seg === active),
      onclick: (e) => {
        active = seg;
        [...e.currentTarget.parentElement.children].forEach((c) =>
          c.setAttribute("aria-pressed", String(c === e.currentTarget)));
        draw();
      } }, seg === "all" ? "All sessions" : seg));
  $("#funnel-controls").replaceChildren(...chips);
  draw();
}

// ---------------------------------------------------------------- MRR

function renderMRR(d) {
  const rows = d.metrics.mrr;
  const posMax = Math.max(...rows.map((r) => MRR_PARTS.filter((p) => p.sign > 0)
    .reduce((a, p) => a + Math.abs(r[p.key]), 0)));
  const negMax = Math.max(...rows.map((r) => MRR_PARTS.filter((p) => p.sign < 0)
    .reduce((a, p) => a + Math.abs(r[p.key]), 0)));

  const padL = 60, padR = 20, padT = 12, padB = 44;
  const width = 900, height = 330;
  const bandW = (width - padL - padR) / rows.length;
  const barW = Math.min(bandW - 10, 34);
  const y = linear(-negMax * 1.12, posMax * 1.12, height - padB, padT);

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
    preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": "Monthly MRR movement" });

  niceTicks(-negMax, posMax, 5).forEach((t) => svg.append(
    s("line", { class: "gridline", x1: padL, x2: width - padR, y1: y(t), y2: y(t) }),
    s("text", { class: "axis-label", x: padL - 8, y: y(t) + 3.5, "text-anchor": "end" },
      (t < 0 ? "-$" : "$") + compact(Math.abs(t)))));

  svg.append(s("line", { class: "axis-line", x1: padL, x2: width - padR, y1: y(0), y2: y(0) }));

  rows.forEach((r, i) => {
    const cx = padL + i * bandW + bandW / 2;
    let up = 0, down = 0;

    for (const part of MRR_PARTS) {
      const v = Math.abs(r[part.key] || 0);
      if (v === 0) continue;
      const h = Math.abs(y(0) - y(v));
      const top = part.sign > 0 ? y(0) - up - h : y(0) + down;
      // 2px surface gap between stacked segments, no borders.
      const rect = s("rect", { x: cx - barW / 2, y: top + 1, width: barW, height: Math.max(h - 2, 1),
        rx: 3, fill: part.color });
      hoverable(rect, ttRows(`${monthLabel(r.month_start)} · ${part.label}`, [
        ["amount", (part.sign > 0 ? "+" : "−") + usd(v)],
        ["closing MRR", usd(r.closing_usd)],
        ["net revenue retention", r.net_revenue_retention_pct === null ? "—" : `${r.net_revenue_retention_pct}%`],
        ["reconciliation gap", `${r.reconciliation_gap_cents} cents`],
      ]));
      svg.append(rect);
      if (part.sign > 0) up += h; else down += h;
    }

    if (i % 2 === 0 || rows.length <= 12) {
      svg.append(s("text", { class: "axis-label", x: cx, y: height - 24, "text-anchor": "middle" },
        monthLabel(r.month_start)));
    }
  });

  svg.append(s("text", { class: "axis-label", x: padL, y: height - 6 },
    "gains stack above the line, losses below · net new MRR is the difference"));

  $("#mrr-chart").replaceChildren(
    legend(MRR_PARTS.map((p) => [p.label, p.color])),
    svg);

  const last = rows.slice(-8);
  $("#mrr-table").replaceChildren(el("table", {},
    el("thead", {}, el("tr", {},
      el("th", {}, "Month"), el("th", {}, "Opening"), el("th", {}, "New"), el("th", {}, "Expansion"),
      el("th", {}, "Reactivation"), el("th", {}, "Contraction"), el("th", {}, "Churn"),
      el("th", {}, "Closing"), el("th", {}, "NRR"), el("th", {}, "Gap"))),
    el("tbody", {}, last.map((r) => el("tr", {},
      el("td", {}, monthLabel(r.month_start)),
      el("td", {}, usd(r.opening_usd)),
      el("td", { class: "pos" }, usd(r.new_usd)),
      el("td", { class: "pos" }, usd(r.expansion_usd)),
      el("td", { class: "pos" }, usd(r.reactivation_usd)),
      el("td", { class: "neg" }, usd(r.contraction_usd)),
      el("td", { class: "neg" }, usd(r.churn_usd)),
      el("td", {}, usd(r.closing_usd)),
      el("td", {}, r.net_revenue_retention_pct === null ? "—" : `${r.net_revenue_retention_pct}%`),
      el("td", {}, `${r.reconciliation_gap_cents}¢`))))));
}

// ---------------------------------------------------------------- line charts

function lineChart(container, opts) {
  const { rows, xKey, series, height = 300, yLabel, xLabel, directLabel = false, formatY = compact } = opts;
  const padL = 52, padR = directLabel ? 128 : 20, padT = 14, padB = 42;
  const width = 900;

  const values = rows.flatMap((r) => series.map((sr) => r[sr.key])).filter((v) => v !== null && v !== undefined);
  const yMax = Math.max(...values);
  const x = linear(0, rows.length - 1, padL, width - padR);
  const y = linear(0, yMax * 1.06, height - padB, padT);

  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
    preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": opts.label || "" });

  niceTicks(0, yMax, 5).forEach((t) => svg.append(
    s("line", { class: "gridline", x1: padL, x2: width - padR, y1: y(t), y2: y(t) }),
    s("text", { class: "axis-label", x: padL - 8, y: y(t) + 3.5, "text-anchor": "end" }, formatY(t))));

  const tickEvery = Math.max(1, Math.ceil(rows.length / 10));
  rows.forEach((r, i) => {
    if (i % tickEvery) return;
    svg.append(s("text", { class: "axis-label", x: x(i), y: height - 22, "text-anchor": "middle" },
      opts.formatX ? opts.formatX(r[xKey]) : r[xKey]));
  });
  if (xLabel) svg.append(s("text", { class: "axis-label", x: padL, y: height - 5 }, xLabel));
  if (yLabel) svg.append(s("text", { class: "axis-label", x: padL - 8, y: padT - 3, "text-anchor": "end" }, yLabel));

  for (const sr of series) {
    const pts = rows.map((r, i) => [x(i), r[sr.key]]).filter(([, v]) => v !== null && v !== undefined);
    const path = pts.map(([px, v], i) => `${i ? "L" : "M"}${px},${y(v)}`).join(" ");
    svg.append(s("path", { d: path, fill: "none", stroke: sr.color, "stroke-width": 2,
      "stroke-linejoin": "round", "stroke-linecap": "round" }));
    if (directLabel && pts.length) {
      const [lx, lv] = pts[pts.length - 1];
      svg.append(s("text", { class: "series-label", x: lx + 8, y: y(lv) + 3.5, fill: sr.color }, sr.label));
    }
  }

  // Crosshair + shared tooltip.
  const cross = s("line", { class: "axis-line", x1: 0, x2: 0, y1: padT, y2: height - padB,
    stroke: C.muted, opacity: 0 });
  const markers = series.map((sr) =>
    s("circle", { r: 4.5, fill: sr.color, stroke: C.surface, "stroke-width": 2, opacity: 0 }));
  svg.append(cross, ...markers);

  const overlay = s("rect", { x: padL, y: padT, width: width - padL - padR, height: height - padT - padB,
    fill: "transparent" });
  overlay.addEventListener("mousemove", (evt) => {
    const box = svg.getBoundingClientRect();
    const scale = width / box.width;
    const px = (evt.clientX - box.left) * scale;
    const i = Math.max(0, Math.min(rows.length - 1, Math.round(((px - padL) / (width - padL - padR)) * (rows.length - 1))));
    const row = rows[i];
    cross.setAttribute("x1", x(i));
    cross.setAttribute("x2", x(i));
    cross.setAttribute("opacity", 0.5);
    series.forEach((sr, k) => {
      const v = row[sr.key];
      const has = v !== null && v !== undefined;
      markers[k].setAttribute("opacity", has ? 1 : 0);
      if (has) { markers[k].setAttribute("cx", x(i)); markers[k].setAttribute("cy", y(v)); }
    });
    tip.show(ttRows(opts.formatTitle ? opts.formatTitle(row[xKey]) : row[xKey],
      series.map((sr) => [sr.label, sr.format ? sr.format(row[sr.key]) : nf(row[sr.key])])
        .concat(opts.extraRows ? opts.extraRows(row) : [])), evt);
  });
  overlay.addEventListener("mouseleave", () => {
    cross.setAttribute("opacity", 0);
    markers.forEach((m) => m.setAttribute("opacity", 0));
    tip.hide();
  });
  svg.append(overlay);

  container.replaceChildren(
    legend(series.map((sr) => [sr.label, sr.color])),
    svg);
}

function renderEngagement(d) {
  const rows = d.metrics.engagement;
  lineChart($("#engagement-chart"), {
    rows,
    xKey: "date_day",
    label: "Daily, weekly and monthly active users",
    formatX: dayLabel,
    formatTitle: (v) => new Date(v + "T00:00:00Z")
      .toLocaleDateString("en-US", { dateStyle: "medium", timeZone: "UTC" }),
    series: [
      { key: "dau", label: "DAU", color: C.s1 },
      { key: "wau", label: "WAU (7d)", color: C.s2 },
      { key: "mau", label: "MAU (28d)", color: C.s3 },
    ],
    extraRows: (r) => [
      ["stickiness (DAU/MAU)", r.dau_over_mau === null ? "—" : `${(r.dau_over_mau * 100).toFixed(1)}%`],
      ["sessions", nf(r.sessions)],
      ...(r.mau_window_complete ? [] : [["note", "28d window incomplete"]]),
    ],
  });
}

function renderFeatures(d) {
  const rows = d.metrics.features;
  const features = [...new Set(rows.map((r) => r.feature))].sort();
  const weeks = [...new Set(rows.map((r) => r.week_start))].sort();
  const colors = [C.s1, C.s2, C.s3, C.s4];

  const wide = weeks.map((w) => {
    const out = { week_start: w };
    features.forEach((f) => {
      const hit = rows.find((r) => r.week_start === w && r.feature === f);
      out[f] = hit ? hit.adoption_rate_pct : null;
    });
    return out;
  });

  lineChart($("#feature-chart"), {
    rows: wide,
    xKey: "week_start",
    label: "Weekly feature adoption as a share of active users",
    formatX: dayLabel,
    formatTitle: (v) => "Week of " + dayLabel(v),
    formatY: (t) => `${t}%`,
    directLabel: true,
    series: features.map((f, i) => ({
      key: f,
      label: f.replace("feature_", ""),
      color: colors[i % colors.length],
      format: (v) => (v === null || v === undefined ? "not launched" : `${v}%`),
    })),
  });
}

// ---------------------------------------------------------------- tables

function renderChannels(d) {
  const rows = d.metrics.channels;
  const maxRoas = Math.max(...rows.map((r) => r.roas_90d || 0));
  const table = el("table", {},
    el("thead", {}, el("tr", {},
      el("th", {}, "Channel"), el("th", {}, "Users"), el("th", {}, "Spend"),
      el("th", {}, "CAC"), el("th", {}, "90d rev / user"), el("th", {}, "90d purchase rate"),
      el("th", {}, "90d ROAS"))),
    el("tbody", {}, rows.map((r) => el("tr", {},
      el("td", { class: "mono" }, r.acquisition_channel),
      el("td", {}, nf(r.users_acquired)),
      el("td", {}, r.spend_cents ? usd(r.spend_cents / 100) : "—"),
      el("td", {}, r.cac_usd === null ? "unpaid" : usd(r.cac_usd, 2)),
      el("td", {}, usd(r.revenue_per_user_90d_usd, 2)),
      el("td", {}, `${r.purchase_rate_90d_pct}%`),
      el("td", { class: "bar-cell" },
        r.roas_90d === null
          ? el("span", {}, "—")
          : [el("span", { class: "bar", style: `width:${(r.roas_90d / maxRoas) * 100}%` }),
             el("span", { style: r.roas_90d >= 1 ? `color:${C.good}` : `color:${C.critical}` },
               `${r.roas_90d.toFixed(2)}×`)])))));

  $("#channel-table").replaceChildren(
    table,
    el("p", { class: "panel-note", style: "margin-top:14px" },
      "ROAS below 1.0 means the channel has not returned its media cost inside 90 days. " +
      "Organic channels carry no media cost, so their CAC is undefined rather than zero — " +
      "a zero would make ROAS infinite and quietly poison any ranking built on it."));
}

function renderRfm(d) {
  const rows = d.metrics.rfm;
  const maxRev = Math.max(...rows.map((r) => r.total_monetary_usd));
  const table = el("table", {},
    el("thead", {}, el("tr", {},
      el("th", {}, "Segment"), el("th", {}, "Users"), el("th", {}, "Avg recency"),
      el("th", {}, "Avg orders"), el("th", {}, "Avg value"), el("th", {}, "Share of revenue"))),
    el("tbody", {}, rows.map((r) => el("tr", {},
      el("td", { class: "mono" }, r.segment),
      el("td", {}, nf(r.users)),
      el("td", {}, `${nf(r.avg_recency_days, 0)}d`),
      el("td", {}, nf(r.avg_frequency, 2)),
      el("td", {}, usd(r.avg_monetary_usd, 2)),
      el("td", { class: "bar-cell" },
        el("span", { class: "bar", style: `width:${(r.total_monetary_usd / maxRev) * 100}%` }),
        el("span", {}, `${r.pct_of_revenue}%`))))));
  $("#rfm-table").replaceChildren(table);
}

// ---------------------------------------------------------------- experiment

function renderExperiment(d) {
  const rows = d.metrics.experiment;
  if (!rows.length) return;
  const control = rows.find((r) => r.variant === "control");
  const treatment = rows.find((r) => r.variant === "treatment");
  const t = treatment || rows[0];
  const significant = t.p_value < 0.05;
  const srmOk = t.srm_p_value >= 0.001;

  // Two bars, emphasis rather than two hues: the story is one comparison.
  const width = 460, height = 178, padL = 96, padR = 74, padT = 18;
  const max = Math.max(control.conversion_rate_pct, treatment.conversion_rate_pct) * 1.25;
  const x = linear(0, max, 0, width - padL - padR);
  const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
    preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": "Conversion by variant" });

  [control, treatment].forEach((r, i) => {
    const y = padT + i * 58;
    const w = Math.max(x(r.conversion_rate_pct), 3);
    const bar = s("rect", { x: padL, y, width: w, height: 32, rx: 4,
      fill: r.variant === "treatment" ? C.s1 : "#3d3d3a" });
    hoverable(bar, ttRows(r.variant, [
      ["users", nf(r.users)],
      ["conversions", nf(r.conversions)],
      ["conversion rate", `${r.conversion_rate_pct}%`],
    ]));
    svg.append(
      s("text", { x: padL - 12, y: y + 20, "text-anchor": "end",
        style: `font-size:12.5px;fill:${C.ink}` }, r.variant),
      bar,
      s("text", { class: "value-label", x: padL + w + 9, y: y + 15,
        style: `font-size:12.5px;fill:${C.ink}` }, `${r.conversion_rate_pct}%`),
      s("text", { class: "value-label", x: padL + w + 9, y: y + 29 },
        `${nf(r.conversions)} / ${nf(r.users)}`));
  });

  svg.append(s("text", { class: "axis-label", x: padL, y: height - 8 },
    "conversion within 14 days of assignment, intention-to-treat"));

  const stats = el("div", { class: "stat-row" },
    [["absolute lift", `${t.absolute_lift_pp > 0 ? "+" : ""}${t.absolute_lift_pp} pp`],
     ["relative lift", `${t.relative_lift_pct > 0 ? "+" : ""}${t.relative_lift_pct}%`],
     ["95% interval", `${t.ci95_low_pp} to ${t.ci95_high_pp} pp`],
     ["z", nf(t.z_score, 2)],
     ["p-value", t.p_value < 0.0001 ? "< 0.0001" : nf(t.p_value, 4)],
     ["SRM p", nf(t.srm_p_value, 3)]]
      .map(([l, v]) => el("div", { class: "stat" },
        el("span", { class: "value" }, v),
        el("span", { class: "label" }, l))));

  $("#experiment-readout").replaceChildren(
    el("div", { class: "exp-grid" },
      el("div", { class: "panel" },
        el("h4", {}, `${t.experiment}`),
        svg),
      el("div", { class: "panel" },
        el("h4", {}, "Readout"),
        el("div", { style: "display:flex;gap:10px;flex-wrap:wrap;margin-bottom:14px" },
          el("span", { class: `verdict-pill ${significant ? "ok" : "warn"}` }, t.verdict),
          el("span", { class: `verdict-pill ${srmOk ? "ok" : "warn"}` }, t.srm_verdict)),
        stats,
        el("p", { class: "panel-note", style: "margin-top:16px" },
          "The confidence interval uses the unpooled standard error, because it describes the " +
          "estimated difference itself; the significance test uses the pooled error, because it " +
          "assumes the null hypothesis that both arms share one rate. Using one for both is a " +
          "common and quietly wrong shortcut."))));
}

// ---------------------------------------------------------------- benchmarks

function renderBenchmarks(d) {
  const wrap = el("div");
  for (const b of d.benchmarks) {
    const max = Math.max(b.with_index_ms, b.without_index_ms);
    const width = 620, rowH = 40, padL = 118, padR = 96;
    const height = rowH * 2 + 14;
    const x = linear(0, max, 0, width - padL - padR);
    const svg = s("svg", { viewBox: `0 0 ${width} ${height}`, width: "100%", height,
      preserveAspectRatio: "xMinYMin meet", role: "img", "aria-label": `${b.name} timings` });

    [["without index", b.without_index_ms, C.s2], ["with index", b.with_index_ms, C.s1]]
      .forEach(([label, ms, color], i) => {
        const y = 8 + i * rowH;
        const w = Math.max(x(ms), 3);
        const bar = s("rect", { x: padL, y, width: w, height: 24, rx: 4, fill: color });
        hoverable(bar, ttRows(label, [["median", `${nf(ms, 2)} ms`], ["rows returned", nf(b.rows)]]));
        svg.append(
          s("text", { x: padL - 12, y: y + 16, "text-anchor": "end",
            style: `font-size:12px;fill:${C.ink2}` }, label),
          bar,
          s("text", { class: "value-label", x: padL + w + 9, y: y + 16,
            style: `font-size:12px;fill:${C.ink}` }, `${nf(ms, 2)} ms`));
      });

    wrap.append(el("div", { class: "bench" },
      el("div", { class: "bench-head" },
        el("p", { class: "bench-q" }, b.question),
        el("span", { class: "bench-speedup",
          style: b.speedup < 1.15 ? `color:${C.muted};font-size:1.05rem` : null },
          b.speedup < 1.15
            ? `${nf(b.speedup, 2)}× — no material gain`
            : `${nf(b.speedup, b.speedup >= 10 ? 0 : 2)}× faster`)),
      el("p", { class: "bench-note" }, b.note),
      svg,
      el("div", { class: "plan" },
        el("div", { class: "plan-box" },
          el("h5", {}, "Plan with the index"),
          el("pre", {}, b.plan_with_index.join("\n"))),
        el("div", { class: "plan-box" },
          el("h5", {}, "Plan without it"),
          el("pre", {}, b.plan_without_index.join("\n")))),
      el("p", { class: "panel-note", style: "margin-top:14px" },
        el("code", {}, b.index_ddl))));
  }
  $("#benchmarks").replaceChildren(wrap);
}

// ---------------------------------------------------------------- sql browser

let SQL_INDEX = new Map();

/* Minimal SQL highlighter. One regex pass over comments, string literals and
 * keywords, in that order of precedence, so a keyword inside a comment or a
 * quoted string is left alone. Escaping is applied per matched token rather than
 * up front, which keeps the match offsets valid. */
const SQL_KEYWORDS = [
  "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "CROSS", "ON", "USING",
  "GROUP\\s+BY", "ORDER\\s+BY", "HAVING", "WITH", "RECURSIVE", "AS", "CASE", "WHEN", "THEN",
  "ELSE", "END", "AND", "OR", "NOT", "IN", "IS", "NULL", "COUNT", "SUM", "AVG", "MIN", "MAX",
  "ROUND", "CAST", "COALESCE", "NULLIF", "DISTINCT", "OVER", "PARTITION\\s+BY", "WINDOW", "ROWS",
  "BETWEEN", "UNBOUNDED", "PRECEDING", "FOLLOWING", "CURRENT\\s+ROW", "ROW_NUMBER", "LAG", "LEAD",
  "NTILE", "FIRST_VALUE", "UNION\\s+ALL", "UNION", "VALUES", "EXISTS", "LIMIT", "DESC", "ASC",
  "DATE", "DATETIME", "JULIANDAY", "STRFTIME", "TYPEOF", "ABS", "SQRT", "EXP", "UPPER", "LOWER",
  "TRIM", "REPLACE", "ESCAPE", "LIKE",
];

const SQL_TOKENS = new RegExp(
  "(--[^\\n]*)"                                   // line comment
  + "|('(?:[^']|'')*')"                           // string literal
  + "|\\b(" + SQL_KEYWORDS.join("|") + ")\\b",    // keyword
  "gi");

function escapeHtml(text) {
  return text.replace(/[&<>]/g, (ch) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[ch]));
}

function highlight(sql) {
  let out = "";
  let last = 0;
  for (const m of sql.matchAll(SQL_TOKENS)) {
    out += escapeHtml(sql.slice(last, m.index));
    const cls = m[1] ? "c" : m[2] ? "s" : "k";
    out += '<span class="' + cls + '">' + escapeHtml(m[0]) + "</span>";
    last = m.index + m[0].length;
  }
  return out + escapeHtml(sql.slice(last));
}

function selectSql(name) {
  const entry = SQL_INDEX.get(name);
  if (!entry) return;
  document.querySelectorAll(".sql-item").forEach((b) =>
    b.setAttribute("aria-current", String(b.dataset.name === name)));
  $("#sql-meta").replaceChildren(
    el("div", { class: "title" }, entry.path || name),
    el("div", { class: "tags" },
      [entry.layer && el("span", { class: "tag" }, entry.layer),
       entry.materialized && el("span", { class: "tag" }, entry.materialized),
       entry.sloc && el("span", { class: "tag" }, `${entry.sloc} lines of SQL`),
       entry.severity && el("span", { class: "tag" }, `severity: ${entry.severity}`)].filter(Boolean)),
    entry.description ? el("p", { class: "panel-note", style: "margin:10px 0 0" }, entry.description) : null);
  $("#sql-code").innerHTML = highlight(entry.sql);
  $("#sql-view-anchor")?.scrollIntoView({ block: "nearest" });
}

function renderSqlBrowser(d) {
  SQL_INDEX = new Map();
  const list = el("div");
  const groups = [
    ["staging", d.lineage.nodes.filter((n) => n.layer === "staging")],
    ["core", d.lineage.nodes.filter((n) => n.layer === "core")],
    ["analytics", d.lineage.nodes.filter((n) => n.layer === "analytics")],
  ];

  for (const [label, nodes] of groups) {
    if (!nodes.length) continue;
    list.append(el("div", { class: "sql-group" }, `${label} · ${nodes.length}`));
    for (const n of nodes) {
      SQL_INDEX.set(n.name, n);
      list.append(el("button", {
        class: "sql-item", type: "button", "data-name": n.name,
        onclick: () => selectSql(n.name),
      }, n.name));
    }
  }

  $("#sql-list").replaceChildren(list);
  selectSql("mart_mrr_movement");
}

// ---------------------------------------------------------------- boot

async function main() {
  let data;
  try {
    const res = await fetch("data/warehouse.json", { cache: "no-cache" });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    data = await res.json();
  } catch (err) {
    $("#hero-note").textContent =
      "Could not load data/warehouse.json. Serve this directory over HTTP " +
      "(python -m http.server) rather than opening the file directly — fetch() is blocked on file:// URLs.";
    return;
  }

  renderHero(data);
  renderLineage(data);
  renderRunChart(data);
  renderTables(data);
  renderTests(data);
  renderVerification(data);
  renderCohortHeatmap(data);
  renderRetentionCurve(data);
  renderFunnel(data);
  renderMRR(data);
  renderEngagement(data);
  renderFeatures(data);
  renderChannels(data);
  renderRfm(data);
  renderExperiment(data);
  renderBenchmarks(data);
  renderSqlBrowser(data);
}

main();
