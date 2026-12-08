/* The business pack's part of the board page. The page provides D (the board), I (items by id), rel(item, relation),
   edges, COLOR, ink, dim, card, dark and wrap(); this file sets PACK. */
function node(i, x, y, w = 138, h = 66) {
  const k = i.fields.kind || '', c = COLOR[i.type];
  const base = {x, y, labelText: wrap(i.title, 15), labelFill: ink, labelFontSize: 14, labelFontWeight: 600, fill: card, stroke: c, lineWidth: 1.5,
    shadowColor: 'rgba(0,0,0,.18)', shadowBlur: 12, shadowOffsetY: 3, cursor: 'pointer'};
  if (k.endsWith('Event')) return {id: i.id, type: 'circle', style: {...base, size: 54, fill: c, stroke: c, labelPlacement: 'bottom'}};
  if (k.endsWith('Gateway')) return {id: i.id, type: 'diamond', style: {...base, size: 56, labelPlacement: 'bottom'}};
  const measured = D.items.some(m => m.type === 'measure' && rel(m, 'measures').includes(i.id));
  const badges = measured ? [{text: 'numbers', placement: 'top', fill: '#fff'}] : [];
  return {id: i.id, type: 'rect', style: {...base, size: [w, h], radius: 12, labelPlacement: 'center', labelTextBaseline: 'middle', badges, badgeBackgroundFill: '#ef6c3b', badgeFontSize: 10}};
}

/* Process: activities left to right by their sequence flows, one lane for each role that performs them. */
function processView() {
  const acts = D.items.filter(i => i.type === 'activity');
  const lane = Object.fromEntries(acts.map(a => [a.id, rel(a, 'performedBy')[0] || '']));
  // An event or a gateway nobody performs sits in the lane of the step before it, or else of the one after.
  const marker = a => /(Event|Gateway)$/.test(a.fields.kind || '');
  for (let n = 0; n < acts.length; n++) for (const a of acts.filter(a => marker(a) && !lane[a.id])) {
    const before = acts.find(b => lane[b.id] && rel(b, 'flowsTo').includes(a.id));
    lane[a.id] = before ? lane[before.id] : lane[rel(a, 'flowsTo').find(id => lane[id])] || '';
  }
  const laneOf = a => lane[a.id];
  const rank = Object.fromEntries(acts.map(a => [a.id, 0]));
  for (let n = 0; n < acts.length; n++) {
    let moved = false;
    for (const a of acts) for (const id of rel(a, 'flowsTo')) {
      if (!(id in rank)) continue;
      // A hand-over to another lane needs less room than the next step in the same one.
      const to = rank[a.id] + (laneOf(I[id]) === laneOf(a) ? 1 : .55);
      if (rank[id] < to && to < acts.length) { rank[id] = to; moved = true; }
    }
    if (!moved) break;
  }
  const order = [...acts].sort((a, b) => rank[a.id] - rank[b.id]);
  const lanes = [...new Set(order.map(laneOf))];
  // Steps too close to share a row in their lane go to a row below; a lane grows to fit its rows.
  const rows = lanes.map(() => []), row = {};
  for (const a of order) {
    const r = rows[lanes.indexOf(laneOf(a))], free = r.findIndex(last => rank[a.id] - last >= .9);
    row[a.id] = free < 0 ? r.length : free;
    r[row[a.id]] = rank[a.id];
  }
  const COL = 168, ROW = 110, GAP = 28, LEFT = 300, width = LEFT + (Math.max(0, ...Object.values(rank)) + 1) * COL;
  const top = []; let y = 0;
  for (const r of rows) { top.push(y); y += Math.max(1, r.length) * ROW + GAP; }
  const nodes = lanes.map((l, n) => ({id: `lane:${l}`, type: 'rect', style: {x: width / 2, y: top[n] + (Math.max(1, rows[n].length) - 1) * ROW / 2,
    size: [width, Math.max(1, rows[n].length) * ROW + GAP - 12], radius: 14, zIndex: -10,
    fill: dark ? '#171a22' : '#eceef4', stroke: dark ? '#272b36' : '#dfe2ea', labelText: wrap(I[l]?.title || 'Not said', 14), labelPlacement: 'left', labelOffsetX: 130,
    labelTextAlign: 'start', labelTextBaseline: 'middle', labelFill: dim, labelFontWeight: 700, labelFontSize: 15}}));
  for (const a of acts) nodes.push(node(a, LEFT + rank[a.id] * COL, top[lanes.indexOf(laneOf(a))] + row[a.id] * ROW));
  return {nodes, edges: edges.filter(e => e.data.rel === 'flowsTo' && e.source in rank && e.target in rank), edge: 'cubic-horizontal'};
}
/* Tools and data: what each step reads and writes, and what is measured. Who does it is in the other view, and
   leaving that and the hand-overs out is what keeps this one readable. */
function webView() {
  const use = edges.filter(e => ['uses', 'produces', 'measures'].includes(e.data.rel) && I[e.source].fields.status !== 'candidate');
  const ids = new Set(use.flatMap(e => [e.source, e.target]));
  const kind = id => I[id].type === 'activity' ? 1 : I[id].type === 'measure' ? 0 : 2;
  // Three columns: numbers, steps in process order, the things they touch, each placed near its steps.
  const order = D.items.filter(i => ids.has(i.id));
  const steps = order.filter(i => kind(i.id) === 1), ROW = 84;
  const at = Object.fromEntries(steps.map((s, n) => [s.id, n * ROW]));
  const height = Math.max(0, (steps.length - 1) * ROW);
  const nodes = steps.map(s => node(s, 380, at[s.id], 200, 56));
  for (const [column, x] of [[0, 0], [2, 760]]) {
    const group = order.filter(i => kind(i.id) === column).map(i => {
      const ys = use.filter(e => e.source === i.id || e.target === i.id).map(e => at[e.source === i.id ? e.target : e.source]).filter(y => y !== undefined);
      return [i, ys.reduce((a, b) => a + b, 0) / (ys.length || 1)];
    }).sort((a, b) => a[1] - b[1]);
    let floor = -Infinity;
    const placed = group.map(([i, y]) => { floor = Math.max(y, floor + 68); return [i, floor]; });
    const over = Math.max(0, (placed.at(-1)?.[1] ?? 0) - height) / 2;
    for (const [i, y] of placed) nodes.push(node(i, x, y - over, 220, 54));
  }
  for (const n of nodes) { n.style.badges = []; n.style.labelText = wrap(I[n.id].title, 26); }
  // Draw every line left to right.
  const x = Object.fromEntries(nodes.map(n => [n.id, n.style.x]));
  return {nodes, edges: use.map(e => x[e.source] <= x[e.target] ? e : {...e, source: e.target, target: e.source}), edge: 'cubic-horizontal'};
}

const PACK = {
  views: [{id: 'flow', label: 'Process', build: processView}, {id: 'web', label: 'Tools and data', build: webView}],
  fields: {value: 'Now', target: 'Target'},
  tag: i => i.fields.status === 'candidate' ? ' · option, not in use' : '',
  lists: () => [
    ['Tools and resources', D.items.filter(i => i.type === 'resource' && i.fields.status !== 'candidate').map(i => [i.id, i.title])],
    ['Options found', D.items.filter(i => i.fields.status === 'candidate').map(i => [i.id, i.title])],
    ['Goals', D.items.filter(i => i.type === 'goal').map(i => [i.id, i.title])],
    ['Limits they keep', D.items.filter(i => i.type === 'policy').map(i => [i.id, i.title])]],
};
