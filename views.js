/* The board page's view when a pack brings none: every item, laid out by its links. The page provides D, I, rel,
   edges, COLOR, ink, dim, card and wrap(); this file sets PACK. */
function allView() {
  const nodes = D.items.map(i => ({id: i.id, type: 'circle', style: {size: 30 + Math.min(26, edges.filter(e => e.source === i.id || e.target === i.id).length * 3),
    fill: COLOR[i.type] || dim, stroke: card, lineWidth: 2, labelText: wrap(i.title, 18), labelFill: ink, labelFontSize: 12, labelPlacement: 'bottom', cursor: 'pointer'}}));
  return {nodes, edges: edges.map(e => ({...e})), edge: 'line',
    layout: {type: 'd3-force', link: {distance: 130}, manyBody: {strength: -420}, collide: {radius: 62}, x: {strength: .08}, y: {strength: .12}}};
}
const PACK = {
  views: [{id: 'all', label: 'Graph', build: allView}],
  lists: () => [...new Set(D.items.map(i => i.type))].map(t => [`Type: ${t}`, D.items.filter(i => i.type === t).map(i => [i.id, i.title])]),
};
