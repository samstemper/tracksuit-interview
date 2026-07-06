const state = {
  data: null,
  tooltip: null,
};

const outcomeIds = {
  "Prompted awareness": "awareness",
  Consideration: "consideration",
  Preference: "preference",
};

const outcomeColors = {
  "Prompted awareness": "#236d70",
  Consideration: "#bb4e2d",
  Preference: "#7a5c0f",
  "Share of search": "#181713",
};

const fmtPct = (v, digits = 1) =>
  v == null || Number.isNaN(v) ? "NA" : `${(v * 100).toFixed(digits)}%`;
const fmtPp = (v, digits = 1) =>
  v == null || Number.isNaN(v) ? "NA" : `${(v * 100).toFixed(digits)} pp`;
const fmtNum = (v, digits = 3) =>
  v == null || Number.isNaN(v) ? "NA" : Number(v).toFixed(digits);
const fmtMonth = (s) =>
  new Date(`${s}T00:00:00`).toLocaleDateString("en-AU", {
    month: "short",
    year: "numeric",
  });
const fmtMonthLong = (s) =>
  new Date(`${s}T00:00:00`).toLocaleDateString("en-AU", {
    month: "long",
    year: "numeric",
  });
const titleCaseLabels = {
  "Prompted awareness": "Prompted Awareness",
  "Share of search": "Share of Search",
  "Brand-health outcomes": "Brand-Health Outcomes",
};
const titleLabel = (label) => titleCaseLabels[label] || label;

function extent(values, pad = 0.05) {
  const clean = values.filter((d) => Number.isFinite(d));
  let min = Math.min(...clean);
  let max = Math.max(...clean);
  if (min === max) {
    min -= 1;
    max += 1;
  }
  const span = max - min;
  return [min - span * pad, max + span * pad];
}

function scaleLinear(domain, range) {
  const [d0, d1] = domain;
  const [r0, r1] = range;
  return (value) => r0 + ((value - d0) / (d1 - d0)) * (r1 - r0);
}

function makeSvg(id, width = 900, height = 560) {
  const svg = document.getElementById(id);
  svg.setAttribute("viewBox", `0 0 ${width} ${height}`);
  svg.innerHTML = "";
  return { svg, width, height };
}

function el(name, attrs = {}, text = null) {
  const node = document.createElementNS("http://www.w3.org/2000/svg", name);
  Object.entries(attrs).forEach(([key, value]) => node.setAttribute(key, value));
  if (text != null) node.textContent = text;
  return node;
}

function showTooltip(event, html) {
  state.tooltip.innerHTML = html;
  state.tooltip.style.opacity = 1;
  state.tooltip.style.left = "0px";
  state.tooltip.style.top = "0px";

  const pad = 14;
  const offset = 14;
  const rect = state.tooltip.getBoundingClientRect();
  let left = event.clientX + offset;
  let top = event.clientY + offset;
  if (left + rect.width + pad > window.innerWidth) {
    left = event.clientX - rect.width - offset;
  }
  if (top + rect.height + pad > window.innerHeight) {
    top = event.clientY - rect.height - offset;
  }
  state.tooltip.style.left = `${Math.max(pad, Math.min(left, window.innerWidth - rect.width - pad))}px`;
  state.tooltip.style.top = `${Math.max(pad, Math.min(top, window.innerHeight - rect.height - pad))}px`;
}

function hideTooltip() {
  state.tooltip.style.opacity = 0;
}

function drawAxes(svg, x, y, xTicks, yTicks, plot, xFormat, yFormat) {
  const grid = el("g", { class: "grid" });
  yTicks.forEach((tick) => {
    grid.appendChild(
      el("line", {
        x1: plot.left,
        x2: plot.right,
        y1: y(tick),
        y2: y(tick),
        stroke: "rgba(24,23,19,0.12)",
      }),
    );
  });
  svg.appendChild(grid);

  const axis = el("g", { class: "axis" });
  axis.appendChild(el("line", { x1: plot.left, x2: plot.right, y1: plot.bottom, y2: plot.bottom }));
  axis.appendChild(el("line", { x1: plot.left, x2: plot.left, y1: plot.top, y2: plot.bottom }));
  xTicks.forEach((tick) => {
    const tx = x(tick);
    axis.appendChild(el("line", { x1: tx, x2: tx, y1: plot.bottom, y2: plot.bottom + 5 }));
    axis.appendChild(el("text", { x: tx, y: plot.bottom + 22, "text-anchor": "middle" }, xFormat(tick)));
  });
  yTicks.forEach((tick) => {
    const ty = y(tick);
    axis.appendChild(el("line", { x1: plot.left - 5, x2: plot.left, y1: ty, y2: ty }));
    axis.appendChild(el("text", { x: plot.left - 10, y: ty + 4, "text-anchor": "end" }, yFormat(tick)));
  });
  svg.appendChild(axis);
}

function addAxisLabels(svg, plot, { xLabel, yLabel, xOffset = 48, yOffset = 52 }) {
  if (xLabel) {
    svg.appendChild(el("text", {
      x: (plot.left + plot.right) / 2,
      y: plot.bottom + xOffset,
      class: "chart-label",
      "text-anchor": "middle",
    }, xLabel));
  }
  if (yLabel) {
    svg.appendChild(el("text", {
      x: -((plot.top + plot.bottom) / 2),
      y: plot.left - yOffset,
      class: "chart-label",
      "text-anchor": "middle",
      transform: "rotate(-90)",
    }, yLabel));
  }
}

function linePath(points, x, y) {
  return points
    .filter((d) => Number.isFinite(d.x) && Number.isFinite(d.y))
    .map((d, i) => `${i === 0 ? "M" : "L"}${x(d.x)},${y(d.y)}`)
    .join(" ");
}

function ribbonPath(points, x, y) {
  const valid = points.filter((d) =>
    Number.isFinite(d.x) && Number.isFinite(d.low) && Number.isFinite(d.high)
  );
  if (!valid.length) return "";
  const upper = valid.map((d, i) => `${i === 0 ? "M" : "L"}${x(d.x)},${y(d.high)}`);
  const lower = valid
    .slice()
    .reverse()
    .map((d) => `L${x(d.x)},${y(d.low)}`);
  return `${upper.join(" ")} ${lower.join(" ")} Z`;
}

function clampLineY(points, minY = -Infinity, maxY = Infinity) {
  return points.map((d) => ({
    ...d,
    y: Math.min(maxY, Math.max(minY, d.y)),
  }));
}

function addCornerLabel(svg, text, x, y) {
  const group = el("g");
  const lines = text.split("\n");
  const width = Math.max(...lines.map((d) => d.length)) * 7.4 + 18;
  const height = lines.length * 17 + 14;
  group.appendChild(el("rect", {
    x,
    y,
    width,
    height,
    rx: 6,
    fill: "rgba(255,250,241,0.92)",
    stroke: "rgba(24,23,19,0.14)",
  }));
  lines.forEach((line, i) => {
    group.appendChild(el("text", {
      x: x + 9,
      y: y + 20 + i * 17,
      "font-size": 12,
      "font-weight": i === 0 ? 800 : 600,
      fill: i === 0 ? "#181713" : "#6a645b",
    }, line));
  });
  svg.appendChild(group);
}

function coefficientLabel(coefficients, outcome) {
  const row = coefficients.find((d) => d.outcome_label === outcome);
  if (!row) return "";
  return `b = ${fmtNum(row.estimate)}${row.stars}\n(${fmtNum(row.std_error)})`;
}

function drawScatter(id, kind, outcome, showPoints = true) {
  const source = state.data.correlations[kind];
  const points = source.points.filter((d) => d.outcome === outcome);
  const lines = source.lines.filter((d) => d.outcome === outcome);
  const { svg, width, height } = makeSvg(id);
  const plot = { left: 74, right: width - 28, top: 34, bottom: height - 66 };

  const xDomain = kind === "static"
    ? [0, 1]
    : extent(points.map((d) => d.x).concat(lines.map((d) => d.x)), 0.08);
  const yDomain = kind === "static"
    ? [0, 1]
    : extent(points.map((d) => d.y).concat(lines.map((d) => d.y)), 0.1);
  if (kind === "dynamic") {
    xDomain[0] = Math.min(xDomain[0], 0);
    xDomain[1] = Math.max(xDomain[1], 0);
    yDomain[0] = Math.min(yDomain[0], 0);
    yDomain[1] = Math.max(yDomain[1], 0);
  }

  const x = scaleLinear(xDomain, [plot.left, plot.right]);
  const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
  const xTicks = kind === "static"
    ? [0, 0.25, 0.5, 0.75, 1]
    : [Math.log(0.5), 0, Math.log(2)].filter((d) => d >= xDomain[0] && d <= xDomain[1]);
  const yTicks = kind === "static"
    ? [0, 0.25, 0.5, 0.75, 1]
    : Array.from({ length: 5 }, (_, i) => yDomain[0] + ((yDomain[1] - yDomain[0]) * i) / 4);

  drawAxes(
    svg,
    x,
    y,
    xTicks,
    yTicks,
    plot,
    kind === "static" ? (d) => fmtPct(d, 0) : (d) => fmtPct(Math.exp(d) - 1, 0),
    (d) => fmtPct(d, 0),
  );

  if (kind === "dynamic") {
    svg.appendChild(el("line", { x1: x(0), x2: x(0), y1: plot.top, y2: plot.bottom, stroke: "rgba(24,23,19,0.18)" }));
    svg.appendChild(el("line", { x1: plot.left, x2: plot.right, y1: y(0), y2: y(0), stroke: "rgba(24,23,19,0.18)" }));
  }

  if (showPoints) {
    points.forEach((d) => {
      const circle = el("circle", {
        cx: x(d.x),
        cy: y(d.y),
        r: 3.2,
        fill: outcomeColors[outcome],
        opacity: 0.45,
      });
      circle.addEventListener("mousemove", (event) => {
        const xText = kind === "static"
          ? `Share of search: ${fmtPct(d.x)}`
          : `Log share change: ${fmtNum(d.x)} (${fmtPct(Math.exp(d.x) - 1)})`;
        const yText = kind === "static"
          ? `${outcome}: ${fmtPct(d.y)}`
          : `${outcome} change: ${fmtPp(d.y)}`;
        showTooltip(event, `<strong>${d.brand}</strong>${d.category}<br>${xText}<br>${yText}`);
      });
      circle.addEventListener("mouseleave", hideTooltip);
      svg.appendChild(circle);
    });
  }

  svg.appendChild(el("path", {
    d: linePath(kind === "static" ? clampLineY(lines, 0) : lines, x, y),
    fill: "none",
    stroke: outcomeColors[outcome] || "#bb4e2d",
    "stroke-width": 3,
  }));
  addCornerLabel(svg, coefficientLabel(source.coefficients, outcome), plot.left + 10, plot.top + 10);
  addAxisLabels(svg, plot, {
    xLabel: kind === "static" ? "Six-month average share of search" : "Change in six-month average share of search",
    yLabel: kind === "static" ? "Percentage of respondents" : "Change in percentage points",
  });
}

function drawMultiLine(id, kind) {
  const source = state.data.correlations[kind];
  const { svg, width, height } = makeSvg(id);
  const plot = { left: 76, right: width - 34, top: 42, bottom: height - 70 };
  const lines = source.lines;
  const xDomain = kind === "static" ? [0, 1] : extent(lines.map((d) => d.x), 0.08);
  const yDomain = kind === "static" ? [0, 1] : extent(lines.map((d) => d.y), 0.1);
  if (kind === "dynamic") {
    xDomain[0] = Math.min(xDomain[0], 0);
    xDomain[1] = Math.max(xDomain[1], 0);
    yDomain[0] = Math.min(yDomain[0], 0);
    yDomain[1] = Math.max(yDomain[1], 0);
  }
  const x = scaleLinear(xDomain, [plot.left, plot.right]);
  const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
  const yTicks = kind === "static"
    ? [0, 0.25, 0.5, 0.75, 1]
    : Array.from({ length: 5 }, (_, i) => yDomain[0] + ((yDomain[1] - yDomain[0]) * i) / 4);
  const xTicks = kind === "static"
    ? [0, 0.25, 0.5, 0.75, 1]
    : [Math.log(0.5), 0, Math.log(2)].filter((d) => d >= xDomain[0] && d <= xDomain[1]);
  drawAxes(svg, x, y, xTicks, yTicks, plot, kind === "static" ? (d) => fmtPct(d, 0) : (d) => fmtPct(Math.exp(d) - 1, 0), (d) => fmtPct(d, 0));
  addAxisLabels(svg, plot, {
    xLabel: kind === "static" ? "Six-month average share of search" : "Change in six-month average share of search",
    yLabel: kind === "static" ? "Percentage of respondents" : "Change in percentage points",
  });

  state.data.outcomes.forEach((outcome, i) => {
    const pts = lines.filter((d) => d.outcome === outcome);
    svg.appendChild(el("path", {
      d: linePath(pts, x, y),
      fill: "none",
      stroke: outcomeColors[outcome],
      "stroke-width": 4,
    }));
    const labelPoint = pts[Math.floor(pts.length * 0.78)] || pts[pts.length - 1];
    if (labelPoint) {
      svg.appendChild(el("text", {
        x: x(labelPoint.x) + 8,
        y: y(labelPoint.y) - 8 + i * 2,
        fill: outcomeColors[outcome],
        "font-weight": 800,
        "font-size": 13,
      }, outcome));
    }
  });
}

function drawTracksuitBrandChart() {
  const { svg, width, height } = makeSvg("tracksuit-brand-chart", 1180, 780);
  const rows = state.data.panel
    .filter((d) => d.category === "Chocolate" && d.brand === "Whittaker's")
    .map((d) => ({
      ...d,
      dateValue: new Date(`${d.month}T00:00:00`).getTime(),
    }))
    .sort((a, b) => a.dateValue - b.dateValue);
  if (!rows.length) return;

  const series = [
    { key: "awareness", label: "Prompted awareness", color: outcomeColors["Prompted awareness"] },
    { key: "consideration", label: "Consideration", color: outcomeColors.Consideration },
    { key: "preference", label: "Preference", color: outcomeColors.Preference },
  ];
  const plot = { left: 82, right: width - 34, top: 62, bottom: height - 72 };
  const xDomain = [rows[0].dateValue, rows[rows.length - 1].dateValue];
  const yDomain = [0, 1];
  const x = scaleLinear(xDomain, [plot.left, plot.right]);
  const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
  const xTicks = rows
    .filter((d) => d.month.endsWith("-01-01"))
    .map((d) => d.dateValue);

  drawAxes(
    svg,
    x,
    y,
    xTicks,
    [0, 0.25, 0.5, 0.75, 1],
    plot,
    (d) => new Date(d).getFullYear().toString(),
    (d) => fmtPct(d, 0),
  );

  svg.appendChild(el("text", { x: plot.left, y: 28, class: "chart-title" }, "Whittaker's · Chocolate"));
  addAxisLabels(svg, plot, {
    xLabel: "Survey month",
    yLabel: "Percentage of respondents",
    yOffset: 58,
  });

  series.forEach((s, i) => {
    const points = rows
      .filter((d) => Number.isFinite(d[s.key]))
      .map((d) => ({ x: d.dateValue, y: d[s.key] }));
    svg.appendChild(el("path", {
      d: linePath(points, x, y),
      fill: "none",
      stroke: s.color,
      "stroke-width": 4,
    }));
    points.forEach((point) => {
      svg.appendChild(el("circle", {
        cx: x(point.x),
        cy: y(point.y),
        r: 3.4,
        fill: s.color,
        opacity: 0.78,
      }));
    });

    const legendX = plot.right - 280;
    const legendY = y(0.95) + i * 32;
    svg.appendChild(el("line", {
      x1: legendX,
      x2: legendX + 34,
      y1: legendY,
      y2: legendY,
      stroke: s.color,
      "stroke-width": 4,
    }));
    svg.appendChild(el("text", {
      x: legendX + 46,
      y: legendY + 5,
      fill: "#181713",
      "font-size": 16,
      "font-weight": 800,
    }, s.label));
  });
}

function drawChocolateShareChart() {
  const { svg, width, height } = makeSvg("chocolate-share-chart", 980, 630);
  const rows = state.data.panel
    .filter((d) => d.category === "Chocolate" && Number.isFinite(d.share))
    .map((d) => ({
      ...d,
      dateValue: new Date(`${d.month}T00:00:00`).getTime(),
    }))
    .sort((a, b) => a.dateValue - b.dateValue);
  if (!rows.length) return;

  const brands = [...new Set(rows.map((d) => d.brand))].sort();
  const palette = ["#236d70", "#bb4e2d", "#7a5c0f", "#7d5fb2", "#247a3f", "#c06c84", "#4f6d7a"];
  const colorFor = new Map(brands.map((brand, i) => [brand, palette[i % palette.length]]));
  const xDomain = [Math.min(...rows.map((d) => d.dateValue)), Math.max(...rows.map((d) => d.dateValue))];
  const yDomain = [0, 1];
  const plot = { left: 82, right: width - 32, top: 108, bottom: height - 68 };
  const x = scaleLinear(xDomain, [plot.left, plot.right]);
  const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
  const monthValues = [...new Set(rows.map((d) => d.month))].sort();
  const xTicks = monthValues
    .filter((month) => month.endsWith("-01-01"))
    .map((month) => new Date(`${month}T00:00:00`).getTime());
  const yTicks = [0, 0.25, 0.5, 0.75, 1];

  drawAxes(
    svg,
    x,
    y,
    xTicks,
    yTicks,
    plot,
    (d) => new Date(d).getFullYear().toString(),
    (d) => fmtPct(d, 0),
  );
  addAxisLabels(svg, plot, {
    xLabel: "Month",
    yLabel: "Share of search",
    yOffset: 58,
  });

  const rowsByMonth = new Map();
  monthValues.forEach((month) => {
    const monthRows = rows.filter((d) => d.month === month);
    const total = monthRows.reduce((sum, d) => sum + d.share, 0) || 1;
    const shares = new Map(monthRows.map((d) => [d.brand, d.share / total]));
    rowsByMonth.set(month, {
      month,
      dateValue: new Date(`${month}T00:00:00`).getTime(),
      shares,
    });
  });
  const cumulativeByMonth = new Map(monthValues.map((month) => [month, 0]));
  const stacked = brands.map((brand) => {
    return {
      brand,
      values: monthValues.map((month) => {
        const row = rowsByMonth.get(month);
        const rawShare = row.shares.get(brand) || 0;
        const lower = cumulativeByMonth.get(month) || 0;
        const point = {
          x: row.dateValue,
          month,
          y0: lower,
          y1: lower + rawShare,
          share: rawShare,
        };
        cumulativeByMonth.set(month, point.y1);
        return point;
      }),
    };
  });

  function stackedAreaPath(points) {
    const top = points.map((d) => `${x(d.x)},${y(d.y1)}`).join("L");
    const bottom = points.slice().reverse().map((d) => `${x(d.x)},${y(d.y0)}`).join("L");
    return `M${top}L${bottom}Z`;
  }

  const hoverMarker = el("circle", {
    r: 4,
    fill: "#181713",
    stroke: "#fffaf1",
    "stroke-width": 2,
    opacity: 0,
    "pointer-events": "none",
  });

  stacked.forEach(({ brand, values }) => {
    const area = el("path", {
      d: stackedAreaPath(values),
      fill: colorFor.get(brand),
      opacity: 0.78,
      stroke: "rgba(255,250,241,0.68)",
      "stroke-width": 1,
      cursor: "default",
    });
    area.addEventListener("mousemove", (event) => {
      const bounds = svg.getBoundingClientRect();
      const viewX = ((event.clientX - bounds.left) / bounds.width) * width;
      const clampedX = Math.max(plot.left, Math.min(plot.right, viewX));
      const nearest = values.reduce((best, point) =>
        Math.abs(x(point.x) - clampedX) < Math.abs(x(best.x) - clampedX) ? point : best
      );
      hoverMarker.setAttribute("cx", x(nearest.x));
      hoverMarker.setAttribute("cy", y((nearest.y0 + nearest.y1) / 2));
      hoverMarker.setAttribute("fill", colorFor.get(brand));
      hoverMarker.setAttribute("opacity", 1);
      showTooltip(
        event,
        `<strong>${brand}</strong>Chocolate<br>${fmtMonth(nearest.month)}<br>Share of search: ${fmtPct(nearest.share)}`,
      );
    });
    area.addEventListener("mouseleave", () => {
      hoverMarker.setAttribute("opacity", 0);
      hideTooltip();
    });
    svg.appendChild(area);
  });
  svg.appendChild(hoverMarker);

  const legend = el("g");
  const legendY = 32;
  const legendStartX = plot.left;
  const legendCols = Math.min(4, brands.length);
  const legendGap = (plot.right - plot.left) / legendCols;
  brands.forEach((brand, i) => {
    const x0 = legendStartX + (i % legendCols) * legendGap;
    const y0 = legendY + Math.floor(i / legendCols) * 24;
    legend.appendChild(el("line", {
      x1: x0,
      x2: x0 + 24,
      y1: y0,
      y2: y0,
      stroke: colorFor.get(brand),
      "stroke-width": 3,
    }));
    legend.appendChild(el("text", {
      x: x0 + 32,
      y: y0 + 4,
      fill: "#181713",
      "font-size": 11,
      "font-weight": 800,
    }, brand));
  });
  svg.appendChild(legend);

}

function drawOutcomeMorph(config) {
  const { svg, width, height } = makeSvg(config.svgId, 980, 720);
  const source = config.source;
  const outcomes = ["Prompted awareness", "Consideration", "Preference"];
  const byPair = new Map();
  source.points.forEach((d) => {
    const key = `${d.brand}|||${d.category}`;
    if (!byPair.has(key)) {
      byPair.set(key, {
        brand: d.brand,
        category: d.category,
        x: d.x,
        values: {},
      });
    }
    byPair.get(key).values[d.outcome] = d.y;
  });
  const points = [...byPair.values()].filter((d) => outcomes.every((outcome) => Number.isFinite(d.values[outcome])));
  const linesByOutcome = new Map(outcomes.map((outcome) => [
    outcome,
    source.lines.filter((d) => d.outcome === outcome),
  ]));
  const lineLength = Math.min(...outcomes.map((outcome) => linesByOutcome.get(outcome).length));
  const plot = { left: 74, right: width - 28, top: 34, bottom: height - 68 };
  const x = scaleLinear(config.xDomain, [plot.left, plot.right]);
  const y = scaleLinear(config.yDomain, [plot.bottom, plot.top]);
  drawAxes(
    svg,
    x,
    y,
    config.xTicks,
    config.yTicks,
    plot,
    config.xFormatter,
    config.yFormatter,
  );
  if (config.showZeroLines) {
    svg.appendChild(el("line", { x1: x(0), x2: x(0), y1: plot.top, y2: plot.bottom, stroke: "rgba(24,23,19,0.18)" }));
    svg.appendChild(el("line", { x1: plot.left, x2: plot.right, y1: y(0), y2: y(0), stroke: "rgba(24,23,19,0.18)" }));
  }
  addAxisLabels(svg, plot, {
    xLabel: config.xLabel,
    yLabel: config.yLabel,
  });

  let selectedCategory = null;
  svg.addEventListener("click", () => {
    selectedCategory = null;
    update();
  });

  const pointNodes = points.map((d) => {
    const node = el("circle", {
      cx: x(d.x),
      cy: y(d.values[outcomes[0]]),
      r: 3.2,
      fill: outcomeColors[outcomes[0]],
      opacity: 0.42,
      cursor: "pointer",
    });
    node.addEventListener("mousemove", (event) => {
      const outcome = currentMorphOutcome();
      showTooltip(
        event,
        `<strong>${d.brand}</strong>${d.category}<br>${config.xTooltipLabel}: ${config.xValueFormatter(d.x)}<br>${outcome}: ${config.yValueFormatter(d.values[outcome])}<br><span class="tooltip-section">Click to highlight this category</span>`,
      );
    });
    node.addEventListener("click", (event) => {
      event.stopPropagation();
      selectedCategory = selectedCategory === d.category ? null : d.category;
      update();
    });
    node.addEventListener("mouseleave", hideTooltip);
    svg.appendChild(node);
    return { node, data: d };
  });

  const linePathNode = el("path", {
    fill: "none",
    stroke: outcomeColors[outcomes[0]],
    "stroke-width": 3,
  });
  svg.appendChild(linePathNode);

  const summaryLineNodes = outcomes.map((outcome) => {
    const node = el("path", {
      d: linePath(
        Number.isFinite(config.lineMinY)
          ? clampLineY(linesByOutcome.get(outcome), config.lineMinY)
          : linesByOutcome.get(outcome),
        x,
        y,
      ),
      fill: "none",
      stroke: outcomeColors[outcome],
      "stroke-width": 3,
      opacity: 0,
    });
    svg.appendChild(node);
    return { node, outcome };
  });

  const summaryLegend = el("g", { opacity: 0 });
  outcomes.forEach((outcome, i) => {
    const x0 = plot.right - 190;
    const y0 = plot.top + 18 + i * 23;
    summaryLegend.appendChild(el("line", {
      x1: x0,
      x2: x0 + 24,
      y1: y0 - 4,
      y2: y0 - 4,
      stroke: outcomeColors[outcome],
      "stroke-width": 3,
    }));
    summaryLegend.appendChild(el("text", {
      x: x0 + 32,
      y: y0,
      fill: "#181713",
      "font-size": 13,
      "font-weight": 800,
    }, titleLabel(outcome)));
  });
  svg.appendChild(summaryLegend);

  const coeffLabelGroup = el("g");
  svg.appendChild(coeffLabelGroup);

  let activeOutcome = outcomes[0];

  function currentMorphOutcome() {
    return activeOutcome;
  }

  function interpolate(a, b, t) {
    return a + (b - a) * t;
  }

  function blendedOutcome(progress) {
    const stepCount = outcomes.length + (config.summaryStep ? 1 : 0);
    const scaled = Math.max(0, Math.min(1, progress)) * (stepCount - 1);
    const summaryT = config.summaryStep
      ? Math.max(0, Math.min(1, scaled - (outcomes.length - 1)))
      : 0;
    const outcomeScaled = Math.min(scaled, outcomes.length - 1);
    const fromIndex = Math.min(outcomes.length - 2, Math.floor(outcomeScaled));
    const toIndex = Math.min(outcomes.length - 1, fromIndex + 1);
    const localT = outcomeScaled - fromIndex;
    return {
      from: outcomes[fromIndex],
      to: outcomes[toIndex],
      t: localT,
      nearest: summaryT >= 0.5 ? "summary" : outcomes[Math.round(outcomeScaled)],
      scaled: outcomeScaled,
      summaryT,
    };
  }

  function update() {
    const section = document.getElementById(config.sectionId);
    const rect = section.getBoundingClientRect();
    const scrollable = rect.height - window.innerHeight;
    const progress = scrollable <= 0 ? 0 : Math.max(0, Math.min(1, -rect.top / scrollable));
    const blend = blendedOutcome(progress);
    activeOutcome = blend.nearest === "summary" ? outcomes[outcomes.length - 1] : blend.nearest;
    const titleKey = blend.nearest === "summary" ? "summary" : activeOutcome;
    document.getElementById(config.titleId).textContent = config.titles[titleKey];
    document.getElementById(config.subtitleId).textContent = config.subtitles[titleKey];

    pointNodes.forEach(({ node, data }) => {
      const yValue = interpolate(data.values[blend.from], data.values[blend.to], blend.t);
      const categorySelected = selectedCategory != null;
      const isSelectedCategory = data.category === selectedCategory;
      const baseOpacity = categorySelected
        ? (isSelectedCategory ? 0.86 : 0.08)
        : 0.42;
      node.setAttribute("cy", y(yValue));
      node.setAttribute("fill", outcomeColors[activeOutcome]);
      node.setAttribute("opacity", baseOpacity * (1 - blend.summaryT));
      node.setAttribute("r", categorySelected && isSelectedCategory ? 4.8 : 3.2);
      node.setAttribute("stroke", categorySelected && isSelectedCategory ? "#181713" : "none");
      node.setAttribute("stroke-width", categorySelected && isSelectedCategory ? 1.2 : 0);
      node.style.pointerEvents = blend.nearest === "summary" ? "none" : "auto";
    });
    if (blend.nearest === "summary") hideTooltip();

    const fromLine = linesByOutcome.get(blend.from).slice(0, lineLength);
    const toLine = linesByOutcome.get(blend.to).slice(0, lineLength);
    const blendedLine = fromLine.map((d, i) => ({
      x: interpolate(d.x, toLine[i].x, blend.t),
      y: interpolate(d.y, toLine[i].y, blend.t),
    }));
    linePathNode.setAttribute("d", linePath(
      Number.isFinite(config.lineMinY) ? clampLineY(blendedLine, config.lineMinY) : blendedLine,
      x,
      y,
    ));
    linePathNode.setAttribute("stroke", outcomeColors[activeOutcome]);
    linePathNode.setAttribute("opacity", 1 - blend.summaryT);
    summaryLineNodes.forEach(({ node }) => {
      node.setAttribute("opacity", blend.summaryT);
    });
    summaryLegend.setAttribute("opacity", blend.summaryT);

    const label = coefficientLabel(source.coefficients, activeOutcome);
    coeffLabelGroup.innerHTML = "";
    coeffLabelGroup.setAttribute("opacity", 1 - blend.summaryT);
    const labelLines = label.split("\n");
    coeffLabelGroup.appendChild(el("rect", {
      x: plot.left + 10,
      y: plot.top + 10,
      width: 92,
      height: 48,
      rx: 6,
      fill: "rgba(255,250,241,0.92)",
      stroke: "rgba(24,23,19,0.14)",
    }));
    labelLines.forEach((line, i) => {
      coeffLabelGroup.appendChild(el("text", {
        x: plot.left + 20,
        y: plot.top + 30 + i * 16,
        fill: i === 0 ? "#181713" : "#6a645b",
        "font-size": 12,
        "font-weight": i === 0 ? 800 : 600,
      }, line));
    });
  }

  window.addEventListener("scroll", update, { passive: true });
  update();
}

function drawStaticMorph() {
  drawOutcomeMorph({
    svgId: "static-morph",
    sectionId: "static-morph-slide",
    titleId: "staticMorphTitle",
    subtitleId: "staticMorphSubtitle",
    source: state.data.correlations.static,
    titles: {
      "Prompted awareness": "Prompted Awareness",
      Consideration: "Consideration",
      Preference: "Preference",
      summary: "Share of Search Across the Funnel",
    },
    subtitles: {
      "Prompted awareness": "Results imply that a 1% increase in share of search increases awareness by approximately 0.1 percentage points.",
      Consideration: "Results imply that a 1% increase in share of search increases consideration by approximately 0.08 percentage points.",
      Preference: "Results imply that a 1% increase in share of search increases preference by approximately 0.04 percentage points.",
      summary: "Share of search is positively related to brand outcomes across the funnel, with the association strongest for awareness and smaller for lower-funnel metrics.",
    },
    xDomain: [0, 1],
    yDomain: [0, 1],
    xTicks: [0, 0.25, 0.5, 0.75, 1],
    yTicks: [0, 0.25, 0.5, 0.75, 1],
    xFormatter: (d) => fmtPct(d, 0),
    yFormatter: (d) => fmtPct(d, 0),
    xValueFormatter: (d) => fmtPct(d),
    yValueFormatter: (d) => fmtPct(d),
    xTooltipLabel: "Share of search",
    xLabel: "Six-month average share of search",
    yLabel: "Percentage of respondents",
    lineMinY: 0,
    summaryStep: true,
    showZeroLines: false,
  });
}

function drawDynamicMorph() {
  const source = state.data.correlations.dynamic;
  const xValues = source.points.map((d) => d.x).concat(source.lines.map((d) => d.x));
  const yValues = source.points.map((d) => d.y).concat(source.lines.map((d) => d.y));
  const xAbs = Math.max(...xValues.filter(Number.isFinite).map((d) => Math.abs(d)), Math.log(2));
  const yAbs = Math.max(...yValues.filter(Number.isFinite).map((d) => Math.abs(d)), 0.1);
  drawOutcomeMorph({
    svgId: "dynamic-morph",
    sectionId: "dynamic-morph-slide",
    titleId: "dynamicMorphTitle",
    subtitleId: "dynamicMorphSubtitle",
    source,
    titles: {
      "Prompted awareness": "Prompted Awareness Change",
      Consideration: "Consideration Change",
      Preference: "Preference Change",
      summary: "Share of Search Changes Across the Funnel",
    },
    subtitles: {
      "Prompted awareness": "Results imply that a 1% greater change in share of search increases changes in awareness by approximately 0.02 percentage points.",
      Consideration: "Results imply that a 1% greater change in share of search increases changes in consideration by approximately 0.01 percentage points.",
      Preference: "Results imply that a 1% greater change in share of search increases changes in preference by approximately 0.005 percentage points.",
      summary: "Similar to the static relationships, changes in share of search are positively related to changes in brand outcomes, with the association strongest for awareness and smaller for lower-funnel metrics.",
    },
    xDomain: [-xAbs * 1.05, xAbs * 1.05],
    yDomain: [-yAbs * 1.08, yAbs * 1.08],
    xTicks: [Math.log(0.5), 0, Math.log(2)],
    yTicks: [-yAbs, -yAbs / 2, 0, yAbs / 2, yAbs],
    xFormatter: (d) => fmtPct(Math.exp(d) - 1, 0),
    yFormatter: (d) => fmtPct(d, 0),
    xValueFormatter: (d) => `${fmtNum(d)} (${fmtPct(Math.exp(d) - 1)})`,
    yValueFormatter: (d) => fmtPp(d),
    xTooltipLabel: "Log share change",
    xLabel: "Change in six-month average share of search (log ratio)",
    yLabel: "Change in percentage points",
    summaryStep: true,
    showZeroLines: true,
  });
}

function drawPanelMatrix() {
  const canvas = document.getElementById("panelMatrix");
  const ctx = canvas.getContext("2d");
  const pairs = state.data.brand_categories;
  const months = state.data.months;
  const panel = state.data.panel;
  const byKey = new Map(panel.map((d) => [`${d.pair_id}|${d.month}`, d]));
  const rect = canvas.getBoundingClientRect();
  const dpr = window.devicePixelRatio || 1;
  const logicalWidth = Math.max(360, Math.round(rect.width));
  const logicalHeight = Math.max(340, Math.round(rect.height));
  canvas.width = Math.round(logicalWidth * dpr);
  canvas.height = Math.round(logicalHeight * dpr);
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  const margin = { left: 56, top: 14, right: 12, bottom: 78 };
  const w = logicalWidth - margin.left - margin.right;
  const h = logicalHeight - margin.top - margin.bottom;
  const cellW = w / months.length;
  const cellH = h / pairs.length;
  const completePanel = panel.filter((d) => isUsableCell(d));
  const maxShare = Math.max(...completePanel.map((d) => d.share || 0));
  const fullPlot = { x: margin.left, y: margin.top, w, h };
  let hoveredCell = null;

  function isUsableCell(d) {
    return d &&
      Number.isFinite(d.share) &&
      Number.isFinite(d.awareness) &&
      Number.isFinite(d.consideration) &&
      Number.isFinite(d.preference);
  }

  function fillCell(d) {
    if (!isUsableCell(d)) return "rgba(255,250,241,0)";
    const shareIntensity = maxShare > 0 ? Math.sqrt(d.share / maxShare) : 0;
    return `rgba(187,78,45,${Math.min(0.95, 0.18 + shareIntensity * 0.72)})`;
  }

  function drawGrid(plot, rows, cols) {
    const localCellW = plot.w / cols.length;
    const localCellH = plot.h / rows.length;
    rows.forEach((pair, r) => {
      cols.forEach((month, c) => {
        const d = byKey.get(`${pair.pair_id}|${month}`);
        ctx.fillStyle = fillCell(d);
        ctx.fillRect(
          plot.x + c * localCellW,
          plot.y + r * localCellH,
          Math.ceil(localCellW) + 0.4,
          Math.ceil(localCellH) + 0.4,
        );
      });
    });

    if (hoveredCell) {
      const localR = rows.findIndex((d) => d.pair_id === hoveredCell.pair_id);
      const localC = cols.indexOf(hoveredCell.month);
      if (localR >= 0 && localC >= 0) {
        ctx.strokeStyle = "#181713";
        ctx.lineWidth = 4;
        ctx.strokeRect(
          plot.x + localC * localCellW,
          plot.y + localR * localCellH,
          localCellW,
          Math.max(localCellH, 2),
        );
      }
    }
  }

  function drawXAxis() {
    const axisY = fullPlot.y + fullPlot.h + 15;
    ctx.strokeStyle = "rgba(24,23,19,0.34)";
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(fullPlot.x, axisY);
    ctx.lineTo(fullPlot.x + fullPlot.w, axisY);
    ctx.stroke();

    const ticks = months.filter((month) => month.endsWith("-01-01"));
    const axisTicks = ticks.length ? ticks : months.filter((_, i) => i % 12 === 0);
    ctx.fillStyle = "#6a645b";
    ctx.font = "700 12px Inter, sans-serif";
    ctx.textAlign = "center";
    ctx.textBaseline = "top";
    axisTicks.forEach((month) => {
      const col = months.indexOf(month);
      if (col < 0) return;
      const xPos = fullPlot.x + col * cellW + cellW / 2;
      ctx.strokeStyle = "rgba(24,23,19,0.28)";
      ctx.beginPath();
      ctx.moveTo(xPos, axisY);
      ctx.lineTo(xPos, axisY + 6);
      ctx.stroke();
      ctx.fillText(month.slice(0, 4), xPos, axisY + 10);
    });
    ctx.fillStyle = "#6a645b";
    ctx.font = "800 12px Inter, sans-serif";
    ctx.fillText("Survey month", fullPlot.x + fullPlot.w / 2, axisY + 34);
    ctx.textAlign = "left";
    ctx.textBaseline = "alphabetic";
  }

  function drawYAxisLabel() {
    ctx.save();
    ctx.translate(15, fullPlot.y + fullPlot.h / 2);
    ctx.rotate(-Math.PI / 2);
    ctx.fillStyle = "#6a645b";
    ctx.font = "800 12px Inter, sans-serif";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText("Brand-category", 0, 0);
    ctx.restore();
  }

  function draw(zoom = 0) {
    ctx.clearRect(0, 0, logicalWidth, logicalHeight);

    drawGrid(fullPlot, pairs, months);

    ctx.strokeStyle = "rgba(24,23,19,0.18)";
    ctx.lineWidth = 1;
    ctx.strokeRect(fullPlot.x, fullPlot.y, fullPlot.w, fullPlot.h);
    drawXAxis();
    drawYAxisLabel();
  }

  function cellFromEvent(event) {
    const rect = canvas.getBoundingClientRect();
    const xPos = (event.clientX - rect.left) * (logicalWidth / rect.width);
    const yPos = (event.clientY - rect.top) * (logicalHeight / rect.height);
    if (
      xPos < fullPlot.x ||
      xPos > fullPlot.x + fullPlot.w ||
      yPos < fullPlot.y ||
      yPos > fullPlot.y + fullPlot.h
    ) {
      return null;
    }
    const col = Math.min(months.length - 1, Math.max(0, Math.floor((xPos - fullPlot.x) / cellW)));
    const row = Math.min(pairs.length - 1, Math.max(0, Math.floor((yPos - fullPlot.y) / cellH)));
    const pair = pairs[row];
    const month = months[col];
    const datum = byKey.get(`${pair.pair_id}|${month}`);
    return isUsableCell(datum) ? datum : null;
  }

  canvas.addEventListener("mousemove", (event) => {
    hoveredCell = cellFromEvent(event);
    if (!hoveredCell) {
      hideTooltip();
      draw();
      return;
    }
    draw();
    showTooltip(
      event,
      `<strong>${hoveredCell.brand}</strong>${hoveredCell.category}<br>${fmtMonth(hoveredCell.month)}<span class="tooltip-section">Google Trends calculation</span>Share of search: ${fmtPct(hoveredCell.share)}<span class="tooltip-section">Tracksuit brand metrics</span>Prompted awareness: ${fmtPct(hoveredCell.awareness)}<br>Consideration: ${fmtPct(hoveredCell.consideration)}<br>Preference: ${fmtPct(hoveredCell.preference)}`,
    );
  });

  canvas.addEventListener("mouseleave", () => {
    hoveredCell = null;
    hideTooltip();
    draw();
  });

  draw(0);
}

function drawShockTable() {
  const table = document.getElementById("shockTable");
  const rows = state.data.shocks.detected
    .slice()
    .sort((a, b) =>
      a.shock_month.localeCompare(b.shock_month) ||
      a.brand_name.localeCompare(b.brand_name) ||
      a.category_name.localeCompare(b.category_name)
    );
  const shockSummary = document.getElementById("shockSummary");
  const positiveCount = state.data.shocks.detected.filter((d) => d.direction === "Positive").length;
  const negativeCount = state.data.shocks.detected.filter((d) => d.direction === "Negative").length;
  if (shockSummary) {
    shockSummary.textContent =
      `Define a shock as the first brand-category month where the log of six-month average share of search changes by at least 0.25. This rule identifies ${state.data.shocks.detected.length} shocks: ${positiveCount} positive and ${negativeCount} negative.`;
  }
  table.innerHTML = `
    <thead><tr>
      <th>Brand</th><th>Category</th><th>Month</th><th>Direction</th><th>Log change</th>
    </tr></thead>
    <tbody>${rows.map((d) => `
      <tr>
        <td>${d.brand_name}</td>
        <td>${d.category_name}</td>
        <td>${fmtMonth(d.shock_month)}</td>
        <td>${d.direction}</td>
        <td>${fmtNum(d.log_share_change)}</td>
      </tr>`).join("")}</tbody>`;
}

function drawCaseStudy() {
  const meta = state.data.shocks.case_study_meta[0];
  const caseChartSize = window.innerWidth >= 900
    ? { width: 1160, height: 590 }
    : { width: 980, height: 820 };
  document.getElementById("caseStudyTitle").textContent = "Case Study: Cocobella Yoghurt";
  document.getElementById("caseStudySubtitle").textContent =
    `In ${fmtMonthLong(meta.shock_month)}, log search interest in ${meta.brand_name} increased by ${fmtNum(meta.log_share_change, 1)}. What happened to brand metrics after?`;
  drawFacetedLines("case-study", baselineCaseStudyRows(state.data.shocks.case_study), {
    width: caseChartSize.width,
    height: caseChartSize.height,
    xKey: "relative_month",
    yKey: "value",
    facetKey: "outcome",
    groupKey: "group",
    groupColors: { Treated: "#bb4e2d", "Control average": "#6a645b" },
    groupLabels: {
      Treated: "Cocobella",
      "Control average": "Average among other Yoghurt brands with no shocks",
    },
    legendLayout: "stacked",
    facetOrder: ["Share of search", "Prompted awareness", "Consideration", "Preference"],
    showLegend: true,
    yFormatter: (d) => fmtPp(d, 0),
    yLabel: "Change vs. pre-shock average",
  });
  setupCaseStudyReveal();
}

function baselineCaseStudyRows(rows) {
  const baseline = new Map();
  rows.forEach((d) => {
    if (d.relative_month < -6 || d.relative_month > -1 || !Number.isFinite(d.value)) return;
    const key = `${d.outcome}|${d.group}`;
    if (!baseline.has(key)) baseline.set(key, []);
    baseline.get(key).push(d.value);
  });
  const averages = new Map(
    [...baseline.entries()].map(([key, values]) => [
      key,
      values.reduce((sum, value) => sum + value, 0) / values.length,
    ]),
  );
  return rows.map((d) => {
    const avg = averages.get(`${d.outcome}|${d.group}`);
    return {
      ...d,
      value: Number.isFinite(avg) && Number.isFinite(d.value) ? d.value - avg : d.value,
    };
  });
}

function setupCaseStudyReveal() {
  const section = document.getElementById("case-study-slide");
  const svg = document.getElementById("case-study");
  const panels = [...svg.querySelectorAll(".facet-panel")];
  if (!section || panels.length < 2) return;

  function update() {
    const rect = section.getBoundingClientRect();
    const scrollable = Math.max(1, rect.height - window.innerHeight);
    const progress = Math.max(0, Math.min(1, -rect.top / scrollable));
    const fadeProgress = Math.max(0, Math.min(1, (progress - 0.28) / 0.34));
    const laterOpacity = fadeProgress * fadeProgress * (3 - 2 * fadeProgress);
    panels.forEach((panel, i) => {
      panel.setAttribute("opacity", i === 0 ? 1 : laterOpacity);
      panel.style.pointerEvents = i === 0 || laterOpacity > 0.45 ? "auto" : "none";
    });
  }

  window.addEventListener("scroll", update, { passive: true });
  update();
}

function drawFacetedLines(id, data, opts) {
  const { svg, width, height } = makeSvg(id, opts.width || 960, opts.height || 620);
  const presentFacets = [...new Set(data.map((d) => d[opts.facetKey]))];
  const orderedFacets = (opts.facetOrder || []).filter((facet) => presentFacets.includes(facet));
  const facets = [...orderedFacets, ...presentFacets.filter((facet) => !orderedFacets.includes(facet))];
  if (opts.showLegend) {
    const groups = [...new Set(data.map((d) => d[opts.groupKey]))];
    const legend = el("g");
    const stackedLegend = opts.legendLayout === "stacked";
    groups.forEach((group, i) => {
      const x0 = stackedLegend ? 58 : width - 360 + i * 170;
      const y0 = stackedLegend ? 22 + i * 25 : 24;
      legend.appendChild(el("line", {
        x1: x0,
        x2: x0 + 34,
        y1: y0,
        y2: y0,
        stroke: opts.groupColors[group] || "#181713",
        "stroke-width": group === "Treated" ? 3.2 : 2.4,
        "stroke-dasharray": group === "Control average" ? "5 5" : "",
      }));
      legend.appendChild(el("text", {
        x: x0 + 44,
        y: y0 + 5,
        class: "legend-label",
      }, opts.groupLabels?.[group] || group));
    });
    svg.appendChild(legend);
  }
  const cols = 2;
  const rows = Math.ceil(facets.length / cols);
  const cellW = width / cols;
  const cellH = height / rows;
  facets.forEach((facet, i) => {
    const facetGroup = el("g", { class: "facet-panel", "data-facet-index": i });
    svg.appendChild(facetGroup);
    const col = i % cols;
    const row = Math.floor(i / cols);
    const originX = col * cellW;
    const originY = row * cellH;
    const hasLegendRow = opts.showLegend && row === 0;
    const stackedLegend = opts.legendLayout === "stacked";
    const plotTop = originY + (hasLegendRow ? (stackedLegend ? 98 : 74) : 42);
    const titleY = originY + (hasLegendRow ? (stackedLegend ? 76 : 54) : 24);
    const plot = { left: originX + 58, right: originX + cellW - 22, top: plotTop, bottom: originY + cellH - 44 };
    const facetData = data.filter((d) => d[opts.facetKey] === facet);
    const xDomain = extent(facetData.map((d) => d[opts.xKey]), 0.02);
    const yDomain = extent(facetData.map((d) => d[opts.yKey]), 0.12);
    yDomain[0] = Math.min(yDomain[0], 0);
    yDomain[1] = Math.max(yDomain[1], 0);
    const x = scaleLinear(xDomain, [plot.left, plot.right]);
    const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
    const xTicks = [-6, -3, 0, 3, 6, 9, 12].filter((d) => d >= xDomain[0] && d <= xDomain[1]);
    const yTicks = [...new Set([yDomain[0], 0, yDomain[1]].map((d) => Number(d.toFixed(6))))].sort((a, b) => a - b);
    drawAxes(facetGroup, x, y, xTicks, yTicks, plot, (d) => d.toString(), opts.yFormatter);
    addAxisLabels(facetGroup, plot, {
      xLabel: "Months relative to shock",
      yLabel: opts.yLabel || "Percentage of respondents",
      xOffset: 36,
      yOffset: 42,
    });
    facetGroup.appendChild(el("line", { x1: x(0), x2: x(0), y1: plot.top, y2: plot.bottom, stroke: "rgba(24,23,19,0.18)" }));
    facetGroup.appendChild(el("line", { x1: plot.left, x2: plot.right, y1: y(0), y2: y(0), stroke: "rgba(24,23,19,0.22)" }));
    facetGroup.appendChild(el("text", { x: plot.left, y: titleY, class: "chart-title" }, titleLabel(facet)));
    [...new Set(facetData.map((d) => d[opts.groupKey]))].forEach((group) => {
      const pts = facetData.filter((d) => d[opts.groupKey] === group).map((d) => ({ x: d[opts.xKey], y: d[opts.yKey] }));
      facetGroup.appendChild(el("path", {
        d: linePath(pts, x, y),
        fill: "none",
        stroke: opts.groupColors[group] || "#181713",
        "stroke-width": group === "Treated" ? 3.2 : 2.4,
        "stroke-dasharray": group === "Control average" ? "5 5" : "",
      }));
    });
  });
}

function drawEventStudyPanel(svgId, sectionId, direction) {
  const data = state.data.shocks.coefficients;
  const { svg, width, height } = makeSvg(svgId, 1160, 700);
  const searchOutcome = "Share of search";
  const brandOutcomes = state.data.outcomes;
  const outcomes = [searchOutcome, ...brandOutcomes];
  const didVariableByOutcome = {
    "Share of search": "share_of_search",
    "Prompted awareness": "PROMPTED_AWARENESS",
    Consideration: "CONSIDERATION",
    Preference: "PREFERENCE",
  };
  const didRows = state.data.shocks.did || [];
  const relativeMonths = data.map((d) => d.relative_month).filter(Number.isFinite);
  const xDomain = [Math.min(...relativeMonths), Math.max(...relativeMonths)];
  const xTicks = [-6, -3, 0, 3, 6, 9, 12].filter((d) => d >= xDomain[0] && d <= xDomain[1]);
  const byOutcome = new Map(outcomes.map((outcome) => [
    outcome,
    data
      .filter((d) => d.outcome === outcome && d.direction === direction)
      .slice()
      .sort((a, b) => a.relative_month - b.relative_month),
  ]));

  const searchGroup = el("g");
  const brandGroup = el("g", { opacity: 0 });
  svg.appendChild(searchGroup);
  svg.appendChild(brandGroup);

  function pathDataFor(outcome) {
    return byOutcome.get(outcome).map((d) => ({
      x: d.relative_month,
      estimate: d.estimate,
      low: d.conf_low,
      high: d.conf_high,
    }));
  }

  function didLabelFor(outcome) {
    const variable = didVariableByOutcome[outcome];
    const row = didRows.find((d) => d.shock_direction === direction && d.variable === variable);
    return row?.label || "";
  }

  function renderSeries(parent, outcome, plot, yDomain) {
    const series = pathDataFor(outcome);
    const x = scaleLinear(xDomain, [plot.left, plot.right]);
    const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
    const ribbon = el("path", {
      d: ribbonPath(series, x, y),
      fill: outcomeColors[outcome],
      opacity: 0.18,
    });
    const line = el("path", {
      d: linePath(series.map((d) => ({ x: d.x, y: d.estimate })), x, y),
      fill: "none",
      stroke: outcomeColors[outcome],
      "stroke-width": 3,
    });
    parent.appendChild(ribbon);
    parent.appendChild(line);
    series.forEach((point) => {
      parent.appendChild(el("circle", {
        cx: x(point.x),
        cy: y(point.estimate),
        r: 2.6,
        fill: outcomeColors[outcome],
      }));
    });
  }

  function domainFor(outcomeList) {
    const values = outcomeList.flatMap((outcome) =>
      byOutcome.get(outcome).flatMap((d) => [d.conf_low, d.conf_high])
    );
    const domain = extent(values, 0.16);
    domain[0] = Math.min(domain[0], 0);
    domain[1] = Math.max(domain[1], 0);
    return domain;
  }

  function drawPanel(parent, outcome, plot, yDomain, includeYLabel = true) {
    const x = scaleLinear(xDomain, [plot.left, plot.right]);
    const y = scaleLinear(yDomain, [plot.bottom, plot.top]);
    drawAxes(parent, x, y, xTicks, [yDomain[0], 0, yDomain[1]], plot, (d) => d.toString(), (d) => fmtNum(d, 2));
    parent.appendChild(el("line", {
      x1: x(0),
      x2: x(0),
      y1: plot.top,
      y2: plot.bottom,
      stroke: "rgba(24,23,19,0.18)",
    }));
    parent.appendChild(el("text", {
      x: plot.left,
      y: plot.top - 16,
      class: "chart-title",
    }, titleLabel(outcome)));
    addAxisLabels(parent, plot, {
      xLabel: "Months relative to shock",
      yLabel: includeYLabel ? "Coefficient" : "",
      xOffset: 38,
      yOffset: 44,
    });
    renderSeries(parent, outcome, plot, yDomain);
    const didLabel = didLabelFor(outcome);
    if (didLabel) addCornerLabel(parent, didLabel, plot.left + 10, plot.top + 10);
  }

  const searchPlot = { left: 86, right: width - 36, top: 54, bottom: height - 72 };
  drawPanel(searchGroup, searchOutcome, searchPlot, domainFor([searchOutcome]));

  const brandDomain = domainFor(brandOutcomes);
  const facetGap = 28;
  const facetTop = 62;
  const facetBottom = height - 74;
  const facetW = (width - 86 - 34 - facetGap * 2) / 3;
  brandOutcomes.forEach((outcome, i) => {
    const left = 86 + i * (facetW + facetGap);
    const plot = {
      left,
      right: left + facetW,
      top: facetTop,
      bottom: facetBottom,
    };
    drawPanel(brandGroup, outcome, plot, brandDomain, i === 0);
  });

  function setGroupOpacity(group, opacity) {
    group.setAttribute("opacity", opacity);
    group.setAttribute("pointer-events", opacity > 0.2 ? "auto" : "none");
  }

  function update() {
    const section = document.getElementById(sectionId);
    const rect = section.getBoundingClientRect();
    const scrollable = rect.height - window.innerHeight;
    const progress = scrollable <= 0 ? 0 : Math.max(0, Math.min(1, -rect.top / scrollable));
    const brandOpacity = Math.max(0, Math.min(1, (progress - 0.35) / 0.35));
    const searchOpacity = 1 - brandOpacity;
    setGroupOpacity(searchGroup, searchOpacity);
    setGroupOpacity(brandGroup, brandOpacity);
  }

  window.addEventListener("scroll", update, { passive: true });
  update();
}

function drawEventStudy() {
  drawEventStudyPanel(
    "event-study-positive",
    "event-study-positive-slide",
    "Positive shock",
  );
  drawEventStudyPanel(
    "event-study-negative",
    "event-study-negative-slide",
    "Negative shock",
  );
}

function fillTextStats() {
  const s = state.data.summary;
  document.getElementById("statCategories").textContent = s.categories;
  document.getElementById("statPairs").textContent = s.brand_categories;
}

function updateProgress() {
  const scrollTop = window.scrollY;
  const max = document.documentElement.scrollHeight - window.innerHeight;
  document.getElementById("progressBar").style.width = `${Math.max(0, Math.min(1, scrollTop / max)) * 100}%`;
}

function installOneStepWheelSnap() {
  let locked = false;
  let unlockTimer = null;

  function snapPositions() {
    const targets = [...document.querySelectorAll(".slide, .morph-snap-point")];
    const positions = targets
      .map((node) => Math.round(node.getBoundingClientRect().top + window.scrollY))
      .filter((value) => value >= 0 && value <= document.documentElement.scrollHeight - window.innerHeight + 2)
      .sort((a, b) => a - b);
    return positions.filter((value, index) => index === 0 || Math.abs(value - positions[index - 1]) > 8);
  }

  function releaseLock() {
    window.clearTimeout(unlockTimer);
    unlockTimer = window.setTimeout(() => {
      locked = false;
    }, 620);
  }

  window.addEventListener("wheel", (event) => {
    if (event.ctrlKey || Math.abs(event.deltaY) < 8) return;
    const scrollable = event.target.closest(".table-panel");
    if (scrollable && scrollable.scrollHeight > scrollable.clientHeight) return;
    event.preventDefault();
    if (locked) return;

    const positions = snapPositions();
    const current = window.scrollY;
    const direction = event.deltaY > 0 ? 1 : -1;
    const target = direction > 0
      ? positions.find((position) => position > current + 12)
      : positions.slice().reverse().find((position) => position < current - 12);
    if (target == null) return;

    locked = true;
    window.scrollTo({ top: target, behavior: "smooth" });
    releaseLock();
  }, { passive: false });
}

async function init() {
  state.tooltip = document.getElementById("tooltip");
  const response = await fetch("data/site_data.json");
  state.data = await response.json();
  fillTextStats();
  drawTracksuitBrandChart();
  drawChocolateShareChart();
  drawPanelMatrix();
  drawStaticMorph();
  drawDynamicMorph();
  drawShockTable();
  drawCaseStudy();
  drawEventStudy();
  updateProgress();
  window.addEventListener("scroll", updateProgress, { passive: true });
  installOneStepWheelSnap();
}

init().catch((error) => {
  console.error(error);
  document.body.insertAdjacentHTML("afterbegin", `<pre class="load-error">${error.message}</pre>`);
});
