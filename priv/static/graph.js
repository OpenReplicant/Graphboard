// The canvas. Two lights: amber is an agent's, ice is a person's. What an agent has in mind glows (the page is told, `glow`), and so,
// when somebody asks, does what their question names (worked out here, `asked`): one or the other, never mixed. A change leaves a ring for
// some seconds, dashed when an agent made it. The slider plays the change log (`history`) from its beginning.
(() => {
  const css = getComputedStyle(document.documentElement);
  const kept = {}, colour = k => kept[k] ??= css.getPropertyValue("--" + k).trim() || css.getPropertyValue("--Thing").trim();
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const AGENT = "255,190,92", PERSON = "168,224,255", INK = "232,236,242", GROUND = "9,13,19";
  const hand = kind => (kind === "agent" ? AGENT : PERSON);
  const RING = 9000; // how long a change is marked, in ms
  const end = x => (typeof x === "object" ? x.id : x), clamp = (x, a, b) => Math.min(Math.max(x, a), b);
  // a kind's name as it is read: depends_on is "depends on"
  const readable = name => name.replace(/_/g, " ").replace(/(?<=[a-z])(?=[A-Z])/g, " ").toLowerCase();
  // from this zoom on the links in sight are named, as far as there is room
  const NAMED = 1.2;
  // with more links than this, arrows and stronger lines are only for what is chosen or pointed at: they cost too much per frame
  const MANY = 1500;
  const q = s => document.querySelector(s);
  const icon = d => `<svg class="icon" viewBox="0 0 16 16" aria-hidden="true"><path d="${d}"/></svg>`;
  const PLAY = icon("M5 3.2v9.6L12.6 8Z"), PAUSE = icon("M5.5 3.5v9m5-9v9");
  const el = (tag, props, ...inside) => { const e = Object.assign(document.createElement(tag), props); e.append(...inside); return e; };

  const shape = (c, type, x, y, r) => {
    c.beginPath();
    if (type === "Decision") { const s = r * 1.25; c.moveTo(x, y - s); c.lineTo(x + s, y); c.lineTo(x, y + s); c.lineTo(x - s, y); c.closePath(); }
    else if (type === "Component") c.rect(x - r * 0.9, y - r * 0.9, r * 1.8, r * 1.8);
    else if (type === "Turn") { const s = r * 1.3; c.moveTo(x, y - s); c.lineTo(x + s, y + s * 0.8); c.lineTo(x - s, y + s * 0.8); c.closePath(); }
    else c.arc(x, y, r, 0, 7);
  };

  window.Graph = {
    mounted() {
      Object.assign(this, { nodes: new Map(), links: new Map(), near: new Map(), hidden: new Set(), beside: new Set(), focus: null,
        told: new Map(), asked: null, unnamed: null, picked: null, kinds: new Map(), unlinked: new Set(), only: null, since: null, warm: new Set(), rings: [], sparks: [], named: new Map(), widths: new Map(), time: null, follow: true });
      const g = this.g = new ForceGraph(this.el)
        .backgroundColor("rgba(0,0,0,0)").nodeId("id").nodeLabel(n => this.label(n)).minZoom(0.05).maxZoom(12)
        .nodeVisibility(n => this.seen(n)).linkVisibility(l => this.shown(l))
        .nodeCanvasObject((n, c, k) => this.draw(n, c, k))
        .nodePointerAreaPaint((n, col, c, k) => { c.fillStyle = col; c.beginPath(); c.arc(n.x, n.y, Math.max(this.size(n) + 2, 7 / k), 0, 7); c.fill(); })
        .linkColor(l => this.linkColour(l)).linkWidth(l => (this.touches(l) || this.fresh(l) || l === this.picked ? 1.8 : 0.6))
        // the head of a link stops at the edge of what it leads to
        .nodeVal(n => (this.size(n) / 4) ** 2).linkDirectionalArrowRelPos(1)
        .linkDirectionalArrowLength(l => (this.touches(l) || this.links.size <= MANY && this.g.zoom() > 0.7 ? 3.5 : 0))
        .linkDirectionalArrowColor(l => this.linkColour(l).replace(/[\d.]+\)$/, a => `${Math.min(1, parseFloat(a) * 3)})`))
        .linkLabel(l => this.about(l, false)).onLinkClick(l => this.pick(l))
        .onNodeClick(n => { this.pick(null); this.pushEvent("open", { id: n.id }); })
        .onBackgroundClick(() => { this.pick(null); if (this.focus) this.pushEvent("close", {}); })
        .onNodeHover(n => { this.over = n?.id; this.el.style.cursor = n ? "pointer" : ""; this.wake(); })
        .onRenderFramePre(() => this.warmUp()).onRenderFramePost((c, k) => this.after(c, k))
        .warmupTicks(30).cooldownTime(6000).onEngineStop(() => this.rest());
      g.d3Force("charge").strength(-42).distanceMax(460);
      g.d3Force("link").distance(l => (l.relation === "part_of" ? 74 : 34)).strength(l => 1 / Math.min(this.degree(l.source), this.degree(l.target), 30));

      this.sized = new ResizeObserver(() => { g.width(this.el.clientWidth).height(this.el.clientHeight); if (this.time) this.strip(); this.again(); this.wake(); });
      this.sized.observe(this.el);
      // whoever moves the canvas by hand is not led away from there
      for (const e of ["wheel", "pointerdown"]) this.el.addEventListener(e, () => this.led(false), { passive: true });
      this.el.tabIndex = 0; this.el.setAttribute("role", "img"); this.el.setAttribute("aria-label", "The graph. Arrows move it, plus and minus zoom, 0 shows all of it.");
      this.el.addEventListener("keydown", e => this.key(e));
      this.clicked = e => this.click(e); this.moved = e => { if (e.target.matches?.("#time input")) { this.stop(); this.to(+e.target.value); } };
      addEventListener("click", this.clicked); addEventListener("input", this.moved);

      const on = { again: () => this.load(), changed: d => this.changed(d), glow: d => this.tell(d), asked: d => this.ask(d.ids, d.texts), focus: d => this.look(d.id),
        only: d => this.keep(d), hide: d => { this.hidden = new Set(d.boards); this.wake(); }, unlink: d => { this.unlinked = new Set(d.kinds); this.wake(); } };
      for (const [name, f] of Object.entries(on)) this.handleEvent(name, f);
      this.loaded = this.load();
    },
    destroyed() { this.stop(); this.sized.disconnect(); removeEventListener("click", this.clicked); removeEventListener("input", this.moved); this.g._destructor(); },
    // what changed while the line was down is not told again
    reconnected() { this.load(); },

    async load() {
      const r = await fetch("/api/graph");
      if (r.status === 401) return location.reload(); // signed out meanwhile
      const d = await r.json(), first = this.nodes.size === 0, have = new Set([...d.nodes, ...d.edges].map(x => x.id));
      if (!this.time) for (const id of [...this.links.keys(), ...this.nodes.keys()]) if (!have.has(id)) this.drop(id);
      this.merge(d); this.show(); this.learn();
      if (first) for (const ms of [60, 1500, 4000]) setTimeout(() => { if (this.follow && !this.focus && !this.asked && !this.time) this.frame(this.nodes.keys(), ms > 60 ? 900 : 0); this.begun = ms > 3000; }, ms);
      this.caption();
    },
    // of each kind of link, what it means and which ontology it is of: asked for once, and again when a new kind turns up
    async learn() {
      if (![...this.links.values()].some(l => !this.kinds.has(l.relation))) return;
      const r = await fetch("/api/terms");
      if (r.ok) for (const t of await r.json()) if (t.kind === "link") this.kinds.set(t.name, t);
      this.wake();
    },
    // what a link says: the two things and the kind between them, what the kind means, and its ontology
    about(l, linked) {
      const t = this.kinds.get(l.relation), name = x => this.nodes.get(end(x))?.name ?? "", box = el("div", { className: "tip" });
      box.append(el("p", {}, `${name(l.source)}  `, el("b", { textContent: readable(l.relation) }), `  ${name(l.target)}`));
      if (t?.about) box.append(el("p", { className: "quiet", textContent: t.about }));
      if (t) {
        const of = `ontology: ${t.vocabulary}`, there = `/ontologies?term=${encodeURIComponent(t.name)}#term-${encodeURIComponent(t.name)}`;
        box.append(el("p", { className: "quiet" }, linked ? el("a", { href: there, textContent: of }) : of, ...(t.iri ? [el("br", {}), t.iri] : [])));
      }
      return box;
    },
    // a link that was clicked or tapped stays told, at the lower left
    pick(l) { if (this.picked === l) return; this.picked = l; this.caption(); this.wake(); },
    merge(d) {
      for (const n of d.nodes) this.nodes.set(n.id, Object.assign(this.nodes.get(n.id) ?? { heat: 0 }, n));
      for (const e of d.edges ?? []) {
        const had = this.links.get(e.id);
        if (had) { had.status = e.status; had.relation = e.relation; continue; }
        if (!this.nodes.has(e.source) || !this.nodes.has(e.target)) continue;
        this.links.set(e.id, { ...e });
        for (const [a, b] of [[e.source, e.target], [e.target, e.source]]) this.near.has(a) ? this.near.get(a).push([b, e]) : this.near.set(a, [[b, e]]);
      }
    },
    // Once the graph has come to rest, what is there stays where it is while something new finds its place, so that nothing swims about.
    show() {
      if (this.rested) for (const n of this.nodes.values()) if (n.x != null && !n.free) { n.fx = n.x; n.fy = n.y; }
      this.g.graphData({ nodes: [...this.nodes.values()], links: [...this.links.values()] });
    },
    rest() { this.rested = true; for (const n of this.nodes.values()) { delete n.fx; delete n.fy; delete n.free; } },
    // something new appears beside what it is linked to
    settle(ids) {
      for (const id of ids) {
        const n = this.nodes.get(id), by = n && n.x == null && (this.near.get(id) ?? []).map(([b]) => this.nodes.get(b)).find(b => b?.x != null);
        if (by) { const a = Math.random() * 7; n.x = by.x + Math.cos(a) * 26; n.y = by.y + Math.sin(a) * 26; n.free = true; }
      }
    },
    changed(d) {
      const fresh = d.nodes.filter(n => !this.nodes.has(n.id)).map(n => n.id), links = d.edges.filter(e => !this.links.has(e.id));
      this.merge(d); this.settle(fresh);
      for (const id of d.gone) this.drop(id);
      if (fresh.length || links.length || d.gone.length) this.show();
      if (links.length) this.learn();
      if (this.picked && !this.links.has(this.picked.id)) this.picked = null;
      const now = this.news = performance.now();
      for (const { name, kind, ids } of d.by) {
        // the ends of a link that was made are marked with it
        const marks = new Map();
        for (const id of ids.slice(0, 200)) {
          const l = this.links.get(id);
          if (this.nodes.has(id)) marks.set(id, true);
          else if (l) { l.at = now; l.kind = kind; for (const x of [l.source, l.target]) if (!marks.has(end(x))) marks.set(end(x), false); }
        }
        const tags = [...marks].filter(([, own]) => own).length || 1;
        let i = 0;
        for (const [id, own] of marks) this.rings.push({ id, kind, at: now + (still.matches ? 0 : Math.min(i++ * 60, 900)), name: (own || tags === 1 && i === 1) && marks.size <= 24 ? name : null });
        if (kind === "agent" && this.follow && !this.focus && !this.asked && !this.time && marks.size && marks.size < 40) requestAnimationFrame(() => this.frame(new Set([...marks.keys(), ...this.top()])));
      }
      if (this.only) for (const id of d.kept) this.keepOne(id);
      if (this.time) this.more();
      this.wake();
    },
    drop(id) {
      if (this.links.delete(id)) { for (const [k, v] of this.near) if (v.some(([, e]) => e.id === id)) this.near.set(k, v.filter(([, e]) => e.id !== id)); return; }
      for (const [b, e] of this.near.get(id) ?? []) { this.links.delete(e.id); if (b !== id) this.near.set(b, (this.near.get(b) ?? []).filter(([x]) => x !== id)); }
      this.near.delete(id); this.nodes.delete(id); this.warm.delete(id);
    },

    // ---- what is lit

    lit() { return this.time ? new Map() : this.asked ?? this.told; },
    async tell(d) {
      await this.loaded;
      const missing = d.nodes.filter(n => !this.nodes.has(n.id));
      if (missing.length) { this.merge({ nodes: missing }); this.show(); }
      const before = this.told;
      this.told = new Map(d.things.filter(([id]) => this.nodes.has(id)));
      if (!this.asked) {
        this.spread(before);
        const top = this.top();
        if (this.begun && this.follow && !this.focus && top.some(id => !before.has(id))) this.frame(top);
      }
      this.caption();
    },
    // what is lit most strongly
    top() { return [...this.told].sort((a, b) => b[1] - a[1]).filter(([, a], i, all) => a > 0.1 && a > all[0][1] * 0.4).slice(0, 8).map(([id]) => id); },
    // two links out; a thing with many links passes little to each
    ask(ids, texts) {
      const before = this.lit();
      // answered from texts, with no thing to light: nothing is dimmed for that
      this.unnamed = ids && !ids.some(id => this.nodes.has(id)) ? { texts } : null;
      if (!ids || this.unnamed) this.asked = null;
      else {
        this.asked = new Map(ids.filter(id => this.nodes.has(id)).map(id => [id, 1]));
        let front = [...this.asked];
        for (let hop = 0; hop < 2; hop++) {
          const next = new Map();
          for (const [id, h] of front) for (const [b] of this.near.get(id) ?? []) {
            const share = h * 0.85 / Math.sqrt(this.near.get(id).length);
            if (share >= 0.04) next.set(b, Math.min(1, (next.get(b) ?? 0) + share));
          }
          front = [...next];
          for (const [b, h] of front) this.asked.set(b, Math.max(this.asked.get(b) ?? 0, h));
        }
        const named = ids.filter(id => this.asked.has(id)).slice(0, 12);
        // once what was found is there, and takes its room
        if (named.length && !this.focus) requestAnimationFrame(() => this.frame(named, 900, 1.7));
      }
      this.spread(before); this.caption();
    },
    // light goes from the stronger to the weaker along the links between them, each after the one that lit it
    spread(before) {
      const lit = this.lit(), now = performance.now(), start = new Map();
      for (const id of [...before.keys(), ...lit.keys()]) this.warm.add(id);
      for (const [id, a] of [...lit].sort((x, y) => y[1] - x[1])) {
        const n = this.nodes.get(id);
        if (!n) continue;
        let from = null;
        for (const [b, e] of this.near.get(id) ?? []) if (start.has(b) && (lit.get(b) > (from ? lit.get(from[0]) : a))) from = [b, e];
        const at = from ? start.get(from[0]) + 260 : 0;
        start.set(id, Math.min(at, 1300));
        n.wait = n.heat > 0.05 || still.matches ? 0 : now + start.get(id);
        if (from && n.wait && this.sparks.length < 60) this.sparks.push({ from: from[0], to: id, at: n.wait - 260, light: this.asked ? PERSON : AGENT });
      }
      this.wake();
    },
    warmUp() {
      const now = performance.now(), dt = Math.min(now - (this.last ?? now), 100), lit = this.lit();
      this.last = now;
      for (const id of this.warm) {
        const n = this.nodes.get(id), aim = lit.get(id) ?? 0;
        if (!n) { this.warm.delete(id); continue; }
        if (n.wait > now) continue;
        n.heat = still.matches ? aim : n.heat + (aim - n.heat) * (1 - Math.exp(-dt / (aim > n.heat ? 160 : 420)));
        if (Math.abs(aim - n.heat) < 0.003) { n.heat = aim; if (!aim) this.warm.delete(id); }
      }
    },
    // drawing goes on while something moves, and stops when nothing does
    wake() {
      this.g.autoPauseRedraw(false); clearTimeout(this.sleep);
      this.sleep = setTimeout(() => {
        const lit = this.lit(), moves = this.rings.length || this.time?.plays || [...this.warm].some(id => Math.abs((this.nodes.get(id)?.heat ?? 0) - (lit.get(id) ?? 0)) > 0.002);
        moves ? this.wake() : this.g.autoPauseRedraw(true);
      }, 1200);
    },

    // ---- where one looks

    look(id) {
      this.focus = id; this.beside = new Set(id ? [id, ...(this.near.get(id) ?? []).map(([b]) => b)] : []);
      if (id) requestAnimationFrame(() => this.frame([id], 600, Math.max(this.g.zoom(), 2)));
      else requestAnimationFrame(() => this.again());
      this.wake();
    },
    // brings these into the part of the canvas that no panel covers
    frame(ids, ms = 900, closest = 2.2) {
      const ns = [...ids].map(id => this.nodes.get(id)).filter(n => n?.x != null && this.seen(n));
      if (!ns.length) return;
      if (!this.focus) this.framed = [ns.map(n => n.id), closest];
      let [x0, x1, y0, y1] = [Infinity, -Infinity, Infinity, -Infinity];
      for (const n of ns) { const r = this.size(n); x0 = Math.min(x0, n.x - r); x1 = Math.max(x1, n.x + r); y0 = Math.min(y0, n.y - r); y1 = Math.max(y1, n.y + r); }
      const W = this.el.clientWidth, H = this.el.clientHeight, side = q(".side")?.getBoundingClientRect(), found = q(".found")?.getBoundingClientRect();
      const right = side && side.width < W * 0.7 ? side.width + 12 : 0, below = side && !right ? side.height : 0;
      const left = found?.width && found.width < W * 0.5 ? found.width + 12 : 0, top = 64 + (found?.width && !left ? found.height : 0), foot = 70 + clamp(performance.now() - this.news < 11000 ? q("#told")?.offsetHeight + 24 : 0, 26, H * 0.36), edge = 56;
      const w = Math.max(W - right - left - 2 * edge, 80), h = Math.max(H - below - top - foot, 80);
      const k = clamp(Math.min(w / (x1 - x0 || 1), h / (y1 - y0 || 1)), 0.08, closest), t = still.matches ? 0 : ms;
      this.g.zoom(k, t).centerAt((x0 + x1) / 2 + (right - left) / 2 / k, (y0 + y1) / 2 + (foot + below - top) / 2 / k, t);
      this.wake();
    },
    // the same in another room: the canvas has another size, or a panel came or went
    again() { if (this.framed && this.follow && !this.focus) { const [ids, closest] = this.framed; this.frame(ids, 500, closest); } },
    led(yes) { if (this.follow === yes) return; this.follow = yes; this.caption(); if (yes) this.frame(this.told.size ? this.top() : this.nodes.keys()); },
    key(e) {
      const g = this.g, { x, y } = g.centerAt(), step = 80 / g.zoom(), go = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key];
      if (go) g.centerAt(x + go[0], y + go[1], still.matches ? 0 : 150);
      else if (e.key === "+" || e.key === "=") g.zoom(g.zoom() * 1.4, 150);
      else if (e.key === "-") g.zoom(g.zoom() / 1.4, 150);
      else if (e.key === "0") this.frame(this.nodes.keys());
      else return;
      e.preventDefault(); this.follow && e.key !== "0" && this.led(false); this.wake();
    },
    // says what the light means, so that nobody takes one for the other
    caption() {
      const box = q("#light"), agent = this.el.dataset.agent;
      const say = (sign, text, ...more) => box.replaceChildren(el("p", { className: sign }, text), ...more);
      const button = (text, does, props = {}) => el("button", { className: "plain", textContent: text, onclick: does, ...props });
      if (this.time) box.replaceChildren();
      else if (this.picked) box.replaceChildren(this.about(this.picked, true), button("Close", () => this.pick(null), { id: "unpick" }));
      else if (this.unnamed) say("person", this.unnamed.texts ? "Answered from texts; it names no thing here" : "Your question names nothing here", button("Clear", () => window.clearAsked()));
      else if (this.only) say("", `Only what changed since ${this.since.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}`, button("Show all", () => this.pushEvent("period", { of: "all" })));
      else if (this.asked) say("person", "Lit by your question", button("Clear", () => window.clearAsked()));
      else if (this.told.size) say("agent", `${agent} has this in mind`, button(this.follow ? "Following" : "Follow", () => this.led(!this.follow), { ariaPressed: String(this.follow) }));
      else box.replaceChildren();
    },

    // ---- only what changed

    keep(d) {
      this.only = d.ids && new Set();
      this.since = d.ids && new Date(Date.now() - d.minutes * 60000);
      if (d.ids) for (const id of d.ids) this.keepOne(id);
      if (this.only?.size) this.frame(this.only);
      this.caption(); this.wake();
    },
    keepOne(id) { const l = this.links.get(id); this.only.add(id); if (l) { this.only.add(end(l.source)); this.only.add(end(l.target)); } },

    // ---- from the start

    click(e) {
      const what = e.target.closest?.("[data-time]")?.dataset.time;
      if (what === "open") this.start();
      if (what === "close") this.finish();
      if (what === "play") this.time.plays ? this.stop() : this.play();
    },
    async start() {
      if (this.time) return;
      this.frame(this.nodes.keys(), 700);
      const t = this.time = { rows: [], life: new Map(), people: [], cursor: null, at: 0, plays: false };
      q("#time").hidden = false; q("#stage").classList.add("then"); this.caption();
      await this.more();
      if (this.time !== t) return;
      this.to(0); this.play(); q("#time [data-time=play]").focus();
    },
    finish() {
      this.stop();
      this.time = null; q("#time").hidden = true; q("#stage").classList.remove("then"); q("[data-time=open]")?.focus();
      this.spread(new Map()); this.caption();
    },
    // reads on in the log from where it was
    async more() {
      const t = this.time, atEnd = t.at === t.rows.length;
      if (t.reading) return void (t.again = true);
      t.reading = true;
      do {
        t.again = false;
        for (let more = true; more;) {
          const d = await new Promise(done => this.pushEvent("history", { after: t.cursor }, done));
          const from = t.people.length;
          t.people.push(...d.people); t.cursor = d.cursor; more = d.more;
          for (const [at, op, , id, who] of d.rows) {
            const i = t.rows.push({ at, op, id, who: who + from }), l = t.life.get(id) ?? { born: 0, gone: Infinity };
            if (op === "added") l.born = i;
            if (op === "removed") l.gone = i;
            t.life.set(id, l);
          }
        }
      } while (t.again);
      t.reading = false;
      if (this.time !== t) return;
      q("#time input").max = t.rows.length; this.strip();
      if (atEnd && t.rows.length && t.at) this.to(t.rows.length);
    },
    to(at) {
      const t = this.time, now = performance.now(), from = t.at;
      t.at = clamp(at, 0, t.rows.length);
      const i = Math.floor(t.at), input = q("#time input"), row = t.rows[Math.max(i - 1, 0)];
      if (t.at > from && i - from < 600) for (let j = Math.floor(from); j < i; j++) { const r = t.rows[j], n = this.nodes.get(r.id); if (n) { n.at = now; n.kind = t.people[r.who]?.kind; } }
      const words = row ? new Date(row.at * 1000).toLocaleString([], { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) : "Nothing yet";
      input.value = i; input.setAttribute("aria-valuetext", `${words}, change ${i} of ${t.rows.length}`);
      input.style.setProperty("--at", t.rows.length ? t.at / t.rows.length : 0);
      q("#time time").textContent = words;
      this.wake();
    },
    play() {
      const t = this.time, n = t.rows.length;
      if (!n) return;
      if (t.at >= n) this.to(0);
      t.plays = true; this.playing();
      // the whole of it in 8 to 24 seconds, however much there is
      const rate = n / clamp(n / 200, 8, 24) / 1000;
      let last = performance.now(), due = 0;
      const tick = now => {
        if (!t.plays) return;
        due += (now - last) * rate; last = now;
        // without motion it goes in ten steps
        if (!still.matches || due >= n / 10) { this.to(t.at + due); due = 0; }
        t.at < n ? t.frame = requestAnimationFrame(tick) : this.stop();
      };
      t.frame = requestAnimationFrame(tick);
    },
    stop() { if (this.time) { this.time.plays = false; cancelAnimationFrame(this.time.frame); this.playing(); } },
    playing() { const b = q("#time [data-time=play]"), on = this.time.plays; b.innerHTML = on ? PAUSE : PLAY; b.setAttribute("aria-label", on ? "Pause" : "Play"); },
    // who wrote what, along the slider: an agent's part above, a person's below, and a line where time passed between two changes
    strip() {
      const c = q("#time canvas"), w = c.clientWidth, h = c.clientHeight, { rows, people } = this.time, x = c.getContext("2d"), dpr = devicePixelRatio || 1;
      c.width = w * dpr; c.height = h * dpr; x.scale(dpr, dpr);
      for (let px = 0, i = 0; px < w; px++) {
        const to = Math.max(Math.ceil((px + 1) / w * rows.length), i), agents = rows.slice(i, to).filter(r => people[r.who]?.kind === "agent").length, share = agents / (to - i || 1);
        if (to > i) { x.fillStyle = `rgb(${AGENT})`; x.fillRect(px, h / 2 - 1 - share * (h / 2 - 1), 1, share * (h / 2 - 1)); x.fillStyle = `rgb(${PERSON})`; x.fillRect(px, h / 2 + 1, 1, (1 - share) * (h / 2 - 1)); }
        i = to;
      }
      x.fillStyle = `rgb(${INK})`;
      for (let i = 1, last = -9; i < rows.length; i++) { const px = i / rows.length * w; if (rows[i].at - rows[i - 1].at > 3600 && px - last > 6) { x.fillRect(px, 0, 1, h); last = px; } }
    },

    // ---- drawing

    then(id) { if (!this.time) return true; const l = this.time.life.get(id), at = Math.floor(this.time.at); return !l || (l.born <= at && at < l.gone); },
    seen(n) { return !this.hidden.has(n.board) && this.then(n.id); },
    shown(l) { const a = this.nodes.get(end(l.source)), b = this.nodes.get(end(l.target)); return a && b && !this.unlinked.has(l.relation) && this.seen(a) && this.seen(b) && this.then(l.id); },
    degree(x) { return (this.near.get(end(x)) ?? []).length || 1; },
    size(n) { return (n.type === "File" ? 0.75 : 1) * Math.min(2.4 + Math.sqrt(this.degree(n)) * 0.75, 15); },
    touches(l) { const f = this.focus ?? this.over; return f && (end(l.source) === f || end(l.target) === f); },
    fresh(l) { return l.at && !this.time ? Math.max(0, 1 - (performance.now() - l.at) / RING) : 0; },
    dim(n) {
      if (this.time) return false;
      if (this.only) return !this.only.has(n.id);
      if (this.focus) return !this.beside.has(n.id) && n.heat < 0.04;
      return this.lit().size > 0 && n.heat < 0.03 && n.id !== this.over;
    },
    // an agent nearly always has something in mind, so the rest stays well in sight beside it
    faint() { return this.only || this.asked || this.focus ? 0.14 : 0.42; },
    linkColour(l) {
      const new_ = this.fresh(l);
      if (new_) return `rgba(${hand(l.kind)},${0.25 + 0.75 * new_})`;
      if (this.only) return this.only.has(l.id) ? `rgba(${INK},${clamp(60 / this.only.size, 0.1, 0.55)})` : "rgba(0,0,0,0)";
      if (this.touches(l)) return `rgba(${INK},.6)`;
      const h = Math.min(this.nodes.get(end(l.source))?.heat ?? 0, this.nodes.get(end(l.target))?.heat ?? 0);
      if (h > 0.03) return `rgba(${this.asked ? PERSON : AGENT},${0.2 + h * 0.6})`;
      return `rgba(140,160,190,${this.asked || this.focus ? 0.045 : this.lit().size ? 0.085 : (l.status === "provisional" ? 0.5 : 1) * (this.g.zoom() >= NAMED && this.links.size <= MANY ? 0.32 : 0.15)})`;
    },
    label(n) { const d = el("div", { className: "hint" }); d.textContent = n.title ? `${n.name}: ${n.title}` : n.name; return d; },
    draw(n, c, k) {
      if (n.x == null) return;
      const r = this.size(n), dim = this.dim(n), now = performance.now();
      if (n.heat > 0.02) {
        const light = this.asked ? PERSON : AGENT, R = r + 4 + n.heat * 26, glow = c.createRadialGradient(n.x, n.y, r * 0.4, n.x, n.y, R);
        glow.addColorStop(0, `rgba(${light},${0.75 * n.heat})`); glow.addColorStop(0.45, `rgba(${light},${0.22 * n.heat})`); glow.addColorStop(1, `rgba(${light},0)`);
        c.fillStyle = glow; c.beginPath(); c.arc(n.x, n.y, R, 0, 7); c.fill();
      }
      if (this.time && now - n.at < 700) { c.fillStyle = `rgba(${hand(n.kind)},${0.5 * (1 - (now - n.at) / 700)})`; c.beginPath(); c.arc(n.x, n.y, r + 4, 0, 7); c.fill(); }
      c.globalAlpha = dim ? this.faint() : n.status === "provisional" ? 0.6 : 0.95;
      shape(c, n.type, n.x, n.y, r);
      if (n.type === "PullRequest") { c.strokeStyle = colour(n.type); c.lineWidth = r * 0.55; c.stroke(); } else { c.fillStyle = colour(n.type); c.fill(); }
      if (n.id === this.focus) { c.strokeStyle = `rgb(${INK})`; c.lineWidth = 1.5 / k; c.beginPath(); c.arc(n.x, n.y, r + 5 / k, 0, 7); c.stroke(); }
      c.globalAlpha = 1;
    },
    after(c, k) {
      const now = performance.now();
      this.sparks = this.sparks.filter(s => {
        const a = this.nodes.get(s.from), b = this.nodes.get(s.to), t = (now - s.at) / 300;
        if (a?.x == null || b?.x == null || t > 1) return false;
        if (t > 0) { const e = t * (2 - t); c.fillStyle = `rgba(${s.light},${1 - t * 0.5})`; c.beginPath(); c.arc(a.x + (b.x - a.x) * e, a.y + (b.y - a.y) * e, 2.6 / Math.sqrt(k), 0, 7); c.fill(); }
        return true;
      });
      this.rings = this.rings.filter(r => now - r.at < RING && this.nodes.has(r.id));
      const tags = [];
      if (!this.time) for (const g of this.rings) {
        const n = this.nodes.get(g.id), t = (now - g.at) / RING, r = this.size(n);
        if (t < 0 || n.x == null || !this.seen(n)) continue;
        c.strokeStyle = `rgba(${hand(g.kind)},${Math.min(1, 2 * (1 - t))})`; c.lineWidth = 1.8 / k;
        // an agent's ring is dashed and turns, a person's is whole
        c.save(); c.translate(n.x, n.y); const R = r + 6 / k;
        if (g.kind === "agent") { c.setLineDash([R * 0.524, R * 0.524]); if (!still.matches) c.rotate(now / 1600); }
        c.beginPath(); c.arc(0, 0, R, 0, 2 * Math.PI); c.stroke();
        if (!still.matches && t < 0.16) { c.globalAlpha = 1 - t / 0.16; c.beginPath(); c.arc(0, 0, R + (t / 0.16) * 34 / k, 0, 2 * Math.PI); c.stroke(); }
        c.restore();
        if (g.name) tags.push([n, g, Math.min(1, 3 * (1 - t))]);
      }
      this.words(c, k, tags);
    },
    // Names come in as they fit: what matters now first, each below, above or beside its thing, and none over another. One that was
    // shown keeps its place before a new one that matters as much, so that they do not flicker.
    words(c, k, tags) {
      const now = performance.now();
      const W = this.el.clientWidth, H = this.el.clientHeight, a = this.g.screen2GraphCoords(0, 0), b = this.g.screen2GraphCoords(W, H);
      const lit = this.lit().size > 0, rung = new Set(this.rings.map(r => r.id)), want = [];
      for (const n of this.nodes.values()) {
        if (n.x == null || n.x < a.x || n.x > b.x || n.y < a.y || n.y > b.y || !this.seen(n)) continue;
        const r = this.size(n) * k, dim = this.dim(n), held = this.named.has(n.id) ? 1 : 0;
        const worth = n.id === this.focus || n.id === this.over ? 1e4 : dim ? (n.type === "Project" && !this.only ? 1 : 0) : rung.has(n.id) && this.rings.length < 40 ? 5e3 : n.heat > 0.06 ? 1e3 * (1 + n.heat)
          : this.focus ? (k > 1.1 ? 400 : 0) : this.only && this.only.size < 80 ? 300 : n.type === "Project" ? 500 : r > (held ? 7.5 : 8.5) && !lit ? r * 10 : 0;
        if (worth) want.push([worth * (1 + held * 0.25) + Math.min(r, 20) / 100, n, dim]);
      }
      want.sort((x, y) => y[0] - x[0]);
      // nor under what floats over the canvas
      if (!(now < this.looked + 300)) {
        const o = this.el.getBoundingClientRect();
        this.looked = now; this.covers = [...document.querySelectorAll("#stage > .bar, #light, #told li, #time, .side, .found")].map(e => e.getBoundingClientRect()).filter(b => b.width).map(b => [b.left - o.left, b.top - o.top, b.right - o.left, b.bottom - o.top]);
      }
      const boxes = [...this.covers], free = (x, y, w, h) => { if (x < 0 || x + w > W) return false; for (const o of boxes) if (x < o[2] && x + w > o[0] && y < o[3] && y + h > o[1]) return false; boxes.push([x, y, x + w, y + h]); return true; };
      const wide = (font, text) => { const key = font + text; let w = this.widths.get(key); if (w == null) { c.font = font; this.widths.set(key, w = c.measureText(text).width); } return w; };
      // in the pixels of the screen, so that a font has one size however near one is
      c.save(); const m = c.getTransform(), dpr = devicePixelRatio || 1; c.setTransform(dpr, 0, 0, dpr, 0, 0);
      const at = n => [(n.x * m.a + m.e) / dpr, (n.y * m.d + m.f) / dpr];
      c.textBaseline = "top"; c.textAlign = "left"; c.lineJoin = "round";
      for (const [n, g, strength] of tags) {
        const [x, y] = at(n), font = "600 11px system-ui, sans-serif", w = wide(font, g.name) + 24, r = this.size(n) * k + 12;
        if (!free(x - w / 2, y - r - 20, w, 19)) continue;
        c.globalAlpha = strength; c.fillStyle = `rgb(${hand(g.kind)})`; c.beginPath(); c.roundRect(x - w / 2, y - r - 20, w, 19, 9.5); c.fill();
        c.fillStyle = `rgb(${GROUND})`; const sx = x - w / 2 + 10, sy = y - r - 10.5; c.beginPath();
        if (g.kind === "agent") { c.moveTo(sx, sy - 4); c.lineTo(sx + 4, sy); c.lineTo(sx, sy + 4); c.lineTo(sx - 4, sy); } else c.arc(sx, sy, 3.2, 0, 7);
        c.fill(); c.font = font; c.fillText(g.name, x - w / 2 + 17, y - r - 16);
      }
      const named = new Map();
      for (const [, n, dim] of want.slice(0, 140)) {
        if (named.size > 44) break;
        const [x, y] = at(n), big = n.type === "Project" || n.id === this.focus, size = big ? 14 : n.heat > 0.3 ? 13 : 12, font = `${big ? 650 : 500} ${size}px system-ui, sans-serif`;
        const text = n.name.length > 34 ? n.name.slice(0, 33) + "…" : n.name, w = wide(font, text), r = this.size(n) * k + (rung.has(n.id) ? 9 : 4), h = size + 3;
        const places = [[x - w / 2, y + r], [x + r + 2, y - h / 2], [x - r - 2 - w, y - h / 2], [x - w / 2, y - r - h]], was = this.named.get(n.id);
        const place = [was, 0, 1, 2, 3].filter((p, i, all) => p != null && all.indexOf(p) === i).find(p => free(places[p][0] - 3, places[p][1] - 1, w + 6, h + 1));
        if (place == null) continue;
        named.set(n.id, place);
        c.globalAlpha = dim ? 0.45 : 1; c.font = font; c.lineWidth = 3.5; c.strokeStyle = `rgba(${GROUND},.88)`; c.fillStyle = `rgb(${INK})`;
        c.strokeText(text, ...places[place]); c.fillText(text, ...places[place]);
      }
      this.linkNames(c, k, at, boxes, wide);
      c.restore(); this.named = named;
    },
    // Along each link its kind: of those that touch what is chosen or under the pointer, and of all that are in sight once one is near
    // enough. A name is upright, stands on a halo, and is left out when the line is shorter than it or something is there already.
    linkNames(c, k, at, boxes, wide) {
      const aim = this.focus ?? this.over, far = k < NAMED;
      if (far && !aim && !this.picked) return;
      const W = this.el.clientWidth, H = this.el.clientHeight, pairs = new Map(), font = "500 11px system-ui, sans-serif";
      for (const l of this.links.values()) {
        const s = l.source, t = l.target, near = l === this.picked || aim != null && (s.id === aim || t.id === aim);
        if (far && !near || s.x == null || t.x == null || !this.shown(l)) continue;
        const [x1, y1] = at(s), [x2, y2] = at(t), x = (x1 + x2) / 2, y = (y1 + y2) / 2;
        if (x < 0 || x > W || y < 0 || y > H) continue;
        // two links between the same two things are one line: both are named on it
        const key = s.id < t.id ? s.id + t.id : t.id + s.id, had = pairs.get(key);
        if (had) { had.names.add(readable(l.relation)); had.near ||= near; }
        else pairs.set(key, { x, y, angle: Math.atan2(y2 - y1, x2 - x1), room: Math.hypot(x2 - x1, y2 - y1) - (this.size(s) + this.size(t)) * k, names: new Set([readable(l.relation)]), near });
      }
      c.font = font; c.textAlign = "center"; c.textBaseline = "middle"; c.lineWidth = 3.5; c.strokeStyle = `rgba(${GROUND},.92)`; c.fillStyle = `rgb(${INK})`;
      let drawn = 0;
      for (const p of [...pairs.values()].sort((a, b) => b.near - a.near)) {
        if (drawn >= 80) break;
        const text = [...p.names].join(", "), w = wide(font, text);
        if (w + 6 > p.room) continue;
        const angle = Math.abs(p.angle) > Math.PI / 2 ? p.angle - Math.sign(p.angle) * Math.PI : p.angle, cos = Math.cos(angle), sin = Math.sin(angle);
        // small boxes along it, since one around a slanted name would take much more room than the name
        const steps = Math.ceil(w / 12), along = Array.from({ length: steps }, (_, i) => (i + 0.5) * w / steps - w / 2)
          .map(d => [p.x + d * cos - 6, p.y + d * sin - 6, p.x + d * cos + 6, p.y + d * sin + 6]);
        if (along.some(([a, b, d, e]) => boxes.some(o => a < o[2] && d > o[0] && b < o[3] && e > o[1]))) continue;
        boxes.push(...along); drawn++;
        c.save(); c.translate(p.x, p.y); c.rotate(angle); c.globalAlpha = p.near || !(this.focus || this.asked) ? 0.95 : 0.5;
        c.strokeText(text, 0, 0); c.fillText(text, 0, 0); c.restore();
      }
      c.globalAlpha = 1;
    }
  };
})();
