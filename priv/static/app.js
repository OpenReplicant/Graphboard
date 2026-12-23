// The canvas. A thing's glow is its activation: what a question names is lit, passes a share on along its links, and fades.
(() => {
  const css = getComputedStyle(document.documentElement);
  const colour = (() => { const c = {}; return k => c[k] ??= css.getPropertyValue("--" + k).trim() || css.getPropertyValue("--Thing").trim(); })();
  const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const end = x => (typeof x === "object" ? x.id : x);

  const Graph = {
    mounted() {
      this.nodes = new Map(); this.links = new Map(); this.near = new Map(); this.hidden = new Set(); this.focus = null; this.lit = false;
      const g = this.g = new ForceGraph(this.el)
        .backgroundColor("rgba(0,0,0,0)").nodeId("id").nodeLabel(n => this.label(n))
        .nodeVisibility(n => !this.hidden.has(n.board)).linkVisibility(l => this.shown(l))
        .nodeCanvasObject((n, c, k) => this.draw(n, c, k))
        .nodePointerAreaPaint((n, col, c) => { c.fillStyle = col; c.beginPath(); c.arc(n.x, n.y, this.size(n) + 2, 0, 7); c.fill(); })
        .linkColor(l => this.linkColour(l)).linkWidth(l => (this.touches(l) ? 1.6 : 0.5))
        .linkDirectionalParticleWidth(3).linkDirectionalParticleSpeed(0.02).linkDirectionalParticleColor(() => css.getPropertyValue("--light"))
        .onNodeClick(n => this.pushEvent("open", { id: n.id })).onBackgroundClick(() => this.pushEvent("close", {}))
        .onNodeHover(n => { this.over = n?.id; this.el.style.cursor = n ? "pointer" : ""; this.wake(); })
        .cooldownTime(9000);
      g.d3Force("charge").strength(-38).distanceMax(420);
      g.d3Force("link").distance(l => (l.relation === "part_of" ? 70 : 32)).strength(l => 1 / Math.min(this.degree(l.source), this.degree(l.target), 30));
      this.fit = () => g.width(innerWidth).height(innerHeight);
      addEventListener("resize", this.fit); this.fit();
      this.handleEvent("changed", d => this.changed(d));
      this.handleEvent("light", d => this.light(d.ids));
      this.handleEvent("focus", d => this.look(d.id));
      this.handleEvent("hide", d => { this.hidden = new Set(d.boards); this.wake(); });
      this.load();
    },
    destroyed() { removeEventListener("resize", this.fit); this.g._destructor(); },
    reconnected() { this.load(); },

    async load() {
      const r = await fetch("/api/graph");
      if (r.status === 401) return location.reload(); // signed out meanwhile
      const d = await r.json(), first = this.nodes.size === 0;
      this.merge(d); this.show();
      if (first) setTimeout(() => this.g.zoomToFit(still ? 0 : 900, 60), 1600);
    },
    merge(d) {
      for (const n of d.nodes) this.nodes.set(n.id, Object.assign(this.nodes.get(n.id) ?? { heat: 0 }, n));
      for (const e of d.edges) if (!this.links.has(e.id) && this.nodes.has(e.source) && this.nodes.has(e.target)) {
        this.links.set(e.id, e);
        for (const [a, b] of [[e.source, e.target], [e.target, e.source]]) this.near.has(a) ? this.near.get(a).push([b, e]) : this.near.set(a, [[b, e]]);
      }
    },
    show() { this.g.graphData({ nodes: [...this.nodes.values()], links: [...this.links.values()] }); },
    changed(d) {
      const fresh = d.nodes.filter(n => !this.nodes.has(n.id)), links = d.edges.filter(e => !this.links.has(e.id));
      this.merge(d);
      // something new appears beside what it is linked to
      for (const f of fresh) { const n = this.nodes.get(f.id), by = (this.near.get(f.id) ?? []).map(([b]) => this.nodes.get(b)).find(b => b.x != null); if (by) { n.x = by.x + Math.random() * 20 - 10; n.y = by.y + Math.random() * 20 - 10; } }
      for (const id of d.gone) this.drop(id);
      if (fresh.length || links.length || d.gone.length) this.show();
      for (const n of d.nodes.slice(0, 200)) this.nodes.get(n.id).heat = 1;
      if (!still) for (const e of links.slice(0, 80)) this.g.emitParticle(this.links.get(e.id));
      this.wake();
    },
    drop(id) {
      if (this.links.delete(id)) { for (const [k, v] of this.near) this.near.set(k, v.filter(([, e]) => e.id !== id)); return; }
      for (const [, e] of this.near.get(id) ?? []) this.links.delete(e.id);
      this.near.delete(id); this.nodes.delete(id);
      for (const [k, v] of this.near) this.near.set(k, v.filter(([b]) => b !== id));
    },

    // two links out; a thing with many links passes little to each
    light(ids) {
      for (const n of this.nodes.values()) n.heat = 0;
      this.lit = ids.length > 0;
      let front = ids.filter(id => this.nodes.has(id)).map(id => [id, 1]);
      for (const [id] of front) this.nodes.get(id).heat = 1;
      for (let hop = 0; hop < 2; hop++) {
        const next = new Map();
        for (const [id, h] of front) for (const [b, e] of this.near.get(id) ?? []) {
          const share = h * 0.85 / Math.sqrt(this.near.get(id).length);
          if (share < 0.04) continue;
          next.set(b, Math.min(1, (next.get(b) ?? 0) + share));
          if (!still && hop === 0 && share > 0.08) this.g.emitParticle(e);
        }
        front = [...next];
        for (const [b, h] of front) { const n = this.nodes.get(b); n.heat = Math.max(n.heat, h); }
      }
      this.wake();
    },
    look(id) {
      this.focus = id;
      const n = id && this.nodes.get(id);
      if (n && n.x != null) { this.g.centerAt(n.x, n.y, still ? 0 : 600); if (this.g.zoom() < 2.2) this.g.zoom(2.2, still ? 0 : 600); }
      this.wake();
    },
    // drawing goes on while something glows, and stops when nothing does
    wake() {
      this.g.autoPauseRedraw(false); clearTimeout(this.sleep);
      this.sleep = setTimeout(() => { if ([...this.nodes.values()].some(n => n.heat > 0.02) && !this.lit) this.wake(); else this.g.autoPauseRedraw(true); }, 1500);
    },

    degree(x) { return (this.near.get(end(x)) ?? []).length || 1; },
    size(n) { return Math.min(2 + Math.sqrt(this.degree(n)) * 0.75, 15); },
    shown(l) { const a = this.nodes.get(end(l.source)), b = this.nodes.get(end(l.target)); return a && b && !this.hidden.has(a.board) && !this.hidden.has(b.board); },
    touches(l) { const f = this.focus ?? this.over; return f && (end(l.source) === f || end(l.target) === f); },
    linkColour(l) {
      if (this.touches(l)) return "rgba(255,212,121,.75)";
      const h = Math.min(this.nodes.get(end(l.source))?.heat ?? 0, this.nodes.get(end(l.target))?.heat ?? 0);
      return h > 0.05 ? `rgba(255,212,121,${0.15 + h * 0.6})` : `rgba(130,155,195,${this.lit || this.focus ? 0.05 : l.status === "provisional" ? 0.07 : 0.16})`;
    },
    label(n) { const d = document.createElement("div"); d.textContent = n.title ? `${n.name}: ${n.title}` : n.name; d.style.maxWidth = "320px"; d.style.whiteSpace = "normal"; return d; },
    draw(n, c, k) {
      const r = this.size(n), f = this.focus, beside = f && (n.id === f || (this.near.get(f) ?? []).some(([b]) => b === n.id));
      if (!this.lit && n.heat > 0) n.heat = Math.max(0, n.heat - 0.004);
      const dim = (this.lit && n.heat < 0.04) || (f && !beside && n.heat < 0.04);
      if (n.heat > 0.04) {
        const R = r + 5 + n.heat * 16, glow = c.createRadialGradient(n.x, n.y, r * 0.5, n.x, n.y, R);
        glow.addColorStop(0, `rgba(255,212,121,${0.65 * n.heat})`); glow.addColorStop(1, "rgba(255,212,121,0)");
        c.fillStyle = glow; c.beginPath(); c.arc(n.x, n.y, R, 0, 7); c.fill();
      }
      c.globalAlpha = dim ? 0.16 : n.status === "provisional" ? 0.6 : 1;
      c.fillStyle = colour(n.type); c.beginPath(); c.arc(n.x, n.y, r, 0, 7); c.fill();
      if (n.id === f) { c.strokeStyle = "#fff"; c.lineWidth = 1.5 / k; c.beginPath(); c.arc(n.x, n.y, r + 2.5 / k, 0, 7); c.stroke(); }
      // names come in as they fit: the large and the lit first
      if (!dim && (n.type === "Project" || r * k > 13 || n.heat > 0.3 || n.id === f || (beside && k > 1.4) || n.id === this.over)) {
        const px = Math.max(11, Math.min(15, r * k * 0.7)) / k, text = n.name.length > 34 ? n.name.slice(0, 33) + "…" : n.name;
        c.font = `${n.type === "Project" ? 650 : 500} ${px}px system-ui, sans-serif`; c.textAlign = "center"; c.textBaseline = "top";
        c.lineWidth = 3 / k; c.strokeStyle = "rgba(11,18,32,.85)"; c.lineJoin = "round";
        c.strokeText(text, n.x, n.y + r + 3 / k); c.fillStyle = "#e4ebf5"; c.fillText(text, n.x, n.y + r + 3 / k);
      }
      c.globalAlpha = 1;
    }
  };

  const token = document.querySelector("meta[name=csrf-token]").content;
  new LiveView.LiveSocket("/live", Phoenix.Socket, { params: { _csrf_token: token }, hooks: { Graph } }).connect();
})();
