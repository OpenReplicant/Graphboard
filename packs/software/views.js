/* A software board's views: the same items under the layout that suits the question. The page provides D, I, rel, edges,
   COLOR, ink, dim, card and wrap(); this file sets PACK. */
function arranged(layout, shape) {
  const nodes = D.items.map(i => {
    const slot = i.type === 'slot', used = i.fields.status === 'in use';
    const style = {labelText: wrap((i.title.split('/').length > 2 ? '…/' + i.title.split('/').slice(-2).join('/') : i.title), 22),
      labelFill: ink, labelFontSize: 12, cursor: 'pointer', fill: card, stroke: COLOR[i.type] || dim, lineWidth: used ? 3.5 : 1.5};
    if (shape === 'box') return {id: i.id, type: slot ? 'diamond' : 'rect', style: {...style, size: slot ? [54, 54] : [176, 42], radius: 9,
      labelPlacement: slot ? 'bottom' : 'center', labelTextBaseline: slot ? 'top' : 'middle', lineDash: i.type === 'option' && !used ? [5, 4] : 0}};
    return {id: i.id, type: slot ? 'diamond' : 'circle', style: {...style, size: slot ? 40 : 30, fill: COLOR[i.type] || dim, stroke: card, labelPlacement: 'bottom'}};
  });
  return {nodes, edges: edges.map(e => ({...e})), edge: shape === 'box' ? 'cubic-horizontal' : 'line', layout};
}
const PACK = {
  views: [
    {id: 'layers', label: 'Dependencies', build: () => arranged({type: 'antv-dagre', rankdir: 'LR', nodesep: 14, ranksep: 90, nodeSize: [176, 42]}, 'box')},
    {id: 'web', label: 'Web', build: () => arranged({type: 'd3-force', link: {distance: 120}, manyBody: {strength: -380}, collide: {radius: 58}, x: {strength: .08}, y: {strength: .12}})},
    {id: 'rings', label: 'Rings', build: () => arranged({type: 'concentric', preventOverlap: true, nodeSize: 70, minNodeSpacing: 40})}],
  fields: {version: 'Version', license: 'Licence', status: 'Status'},
  lists: () => [
    ['Slots', D.items.filter(i => i.type === 'slot').map(i => [i.id, i.title])],
    ['Options', D.items.filter(i => i.type === 'option').map(i => [i.id, i.title + (i.fields.status ? ' · ' + i.fields.status : '')])]],
};
