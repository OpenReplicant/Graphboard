// The design module's part of the content screen (cms.html): slots, parameters and connections.
(() => {
function knobControl(i) {
  const v = i.values, choices = v.choices && [].concat(v.choices).map(String), now = v.value ?? '';
  const set = value => act({do: 'tune', item: i.id, value});
  if (choices) { const s = el('select', {onchange: () => set(s.value)}, el('option', {value: '', textContent: v.default != null ? `default (${v.default})` : 'not set'}), choices.map(c => el('option', {value: c, textContent: c}))); s.value = String(now); return s; }
  const input = el('input', {value: now, placeholder: v.default != null ? `default ${v.default}` : 'not set', size: 14, type: v.min != null || v.max != null ? 'number' : 'text', min: v.min ?? '', max: v.max ?? ''});
  input.onkeydown = e => { if (e.key === 'Enter') set(input.value); };
  return el('span', {}, input, ' ', el('button', {textContent: 'Set', onclick: () => set(input.value)}), v.unit ? ` ${v.unit}` : '');
}
const range = v => v.choices ? [].concat(v.choices).join(', ') : v.min != null || v.max != null ? `${v.min ?? '…'} to ${v.max ?? '…'}` : 'any';
const verdictText = o => el('span', {className: o.verdict}, o.verdict === 'unjudged' ? 'offered' : o.verdict, o.failures?.length ? `: ${o.failures.join('; ')}` : o.unknowns?.length ? `: find out ${o.unknowns.join(', ')}` : '', o.verdict === 'fits' && o.unsourced.length ? ` (no stated source for ${o.unsourced.join(', ')})` : '');
const need = (k, v) => k === 'that' ? [].concat(v).join('; ') : typeof v !== 'object' ? `${k} = ${v}` : Object.entries(v).map(([op, w]) => `${k} ${{equals: '=', min: '≥', max: '≤', one_of: 'one of', has: 'has'}[op]} ${[].concat(w).join(', ')}`).join(', ');

const sections = {
  slots: {label: 'Slots', optional: true, count: () => ofType('slot').length, show() {
    return [dim('A slot is filled by one of several alternatives, each judged against what the slot requires.'), ...matching(ofType('slot')).map(s => card(null, el('h3', {}, itemLink(s.id)),
      Object.entries(s.requires || {}).map(([k, v]) => dim('requires ' + need(k, v))),
      (D.slots[s.id] || []).map(o => el('div', {}, itemLink(o.id), ' · ', verdictText(o))), !(D.slots[s.id] || []).length && dim('Nothing offered yet.')))];
  }},
  parameters: {label: 'Parameters', optional: true, count: () => ofType('parameter').length, show() {
    return [dim('A parameter is a knob, tuned within choices or a range. Setting one records your choice in this board; it does not reconfigure anything outside it.'),
      table(['Parameter', 'Of', 'Setting', 'Allowed', 'State'], matching(ofType('parameter')).map(i => ['/item/' + encodeURIComponent(i.id), i.title, joined((i.rel.paramOf || []).map(itemLink)), knobControl(i), range(i.values), el('span', {className: i.knob.verdict}, i.knob.failures.join('; ') || (i.knob.set ? 'set' : i.knob.now != null ? 'default' : 'not set'))]))];
  }},
  connections: {label: 'Connections', optional: true, count: () => ofType('connection').length, show() {
    return [dim('A connection joins two ports; each port’s requirements are checked against the other.'), table(['Connection', 'Joins', 'State'], matching(ofType('connection')).map(c => ['/item/' + encodeURIComponent(c.id), c.title, joined((c.rel.joins || []).map(itemLink)), (c.judged || [''])[0]]))];
  }},
};

const item = i => ({
  hide: i.type === 'parameter' ? ['value'] : [],
  before: [i.type === 'parameter' && card('Setting', knobControl(i), dim(`Allowed: ${range(i.values)}. ${i.knob.failures.join('; ')} Recorded in this board only.`))],
  after: [Object.keys(i.requires || {}).length ? card('Requires', Object.entries(i.requires).map(([k, v]) => el('div', {textContent: need(k, v)}))) : null,
    i.type === 'slot' && card('Options', (D.slots[i.id] || []).map(o => el('div', {}, itemLink(o.id), ' · ', verdictText(o))), !(D.slots[i.id] || []).length && dim('Nothing offered yet.')),
    i.type === 'connection' && card('Fit', (i.judged || []).map(t => el('div', {textContent: t})))],
});

MODULES.design = {sections, item};
})();
