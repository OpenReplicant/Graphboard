// What the page does by itself, beside the canvas (graph.js): the panel of the companion, the keys, clocks, and the live socket.
(() => {
  const root = document.documentElement, q = s => document.querySelector(s);
  const save = o => { try { localStorage.setItem("graphboard.beside", JSON.stringify(o)); } catch {} };
  const saved = (() => { try { return JSON.parse(localStorage.getItem("graphboard.beside")) ?? {}; } catch { return {}; } })();
  const least = 280, most = () => Math.max(least, innerWidth - 340);
  const dock = { width: saved.width || 0, closed: !!saved.closed };

  // kept on <html>, which LiveView does not draw again
  const put = () => {
    root.toggleAttribute("data-closed", dock.closed);
    dock.width ? root.style.setProperty("--beside", Math.min(Math.max(dock.width, least), most()) + "px") : root.style.removeProperty("--beside");
    const edge = q("#edge"), side = q("#beside");
    if (edge && side) for (const [k, v] of [["valuemin", least], ["valuemax", most()], ["valuenow", side.offsetWidth || least]]) edge.setAttribute("aria-" + k, Math.round(v));
  };
  const widen = w => { dock.width = Math.min(Math.max(Math.round(w), least), most()); put(); save(dock); };
  put();
  addEventListener("resize", put);
  addEventListener("click", e => {
    const b = e.target.closest?.("[data-dock]");
    if (b) { dock.closed = b.dataset.dock === "close"; put(); save(dock); (dock.closed ? q("[data-dock=open]") : q("#beside textarea") ?? q("#beside button"))?.focus(); }
    const me = q("#me[open]"); // a menu shuts when something else is clicked
    if (me && !me.contains(e.target)) me.open = false;
  });

  const Edge = {
    mounted() {
      const el = this.el;
      put();
      el.addEventListener("pointerdown", e => { el.setPointerCapture(e.pointerId); el.classList.add("held"); e.preventDefault(); });
      el.addEventListener("pointermove", e => { if (el.hasPointerCapture(e.pointerId)) widen(e.clientX); });
      el.addEventListener("lostpointercapture", () => el.classList.remove("held"));
      el.addEventListener("dblclick", () => { dock.width = 0; put(); save(dock); });
      el.addEventListener("keydown", e => {
        const now = q("#beside").offsetWidth, to = { ArrowLeft: now - 24, ArrowRight: now + 24, Home: least, End: most() }[e.key];
        if (to != null) { e.preventDefault(); widen(to); }
      });
    }
  };
  const Clock = {
    mounted() { this.updated(); },
    updated() {
      const at = new Date(this.el.dateTime), today = at.toDateString() === new Date().toDateString();
      this.el.textContent = at.toLocaleString([], today ? { hour: "2-digit", minute: "2-digit" } : { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
    }
  };

  // what a map is drawn with (map.js, by G6) is fetched when one is first shown
  let tools;
  const script = src => new Promise((done, failed) => document.head.append(Object.assign(document.createElement("script"), { src, onload: done, onerror: failed })));
  const Laid = {
    async mounted() {
      await (tools ??= script("/assets/g6-5.1.1.min.js").then(() => script("/assets/map.js")).catch(e => { tools = null; throw e; }));
      if (this.gone) return;
      this.map = cascodeMap(this.el, this.data(), { pick: id => id && id !== this.el.dataset.thing && this.pushEvent("open", { id }) });
      this.map.select(this.el.dataset.thing);
    },
    updated() { this.map?.show(this.data()); this.map?.select(this.el.dataset.thing); },
    destroyed() { this.gone = true; this.map?.close(); },
    data() { return JSON.parse(this.el.dataset.map); }
  };

  const typing = el => el.matches?.("input, textarea, select, [contenteditable]");
  addEventListener("keydown", e => {
    if (e.key === "/" && !typing(e.target) && !e.ctrlKey && !e.metaKey && q("#ask")) { e.preventDefault(); q("#ask input").focus(); }
    if (e.key !== "Escape" || !q("#stage") || q("#beside")?.contains(e.target)) return;
    const open = q("#unpick") ?? q("#me[open] summary") ?? q("#time:not([hidden]) [data-time=close]") ?? q(".side .close");
    const ask = q("#ask input");
    if (open) open.click();
    else if (ask.value) window.clearAsked();
  });
  window.clearAsked = () => { const ask = q("#ask input"); ask.value = ""; ask.dispatchEvent(new Event("input", { bubbles: true })); };

  const token = q("meta[name=csrf-token]").content;
  new LiveView.LiveSocket("/live", Phoenix.Socket, { params: { _csrf_token: token }, hooks: { ...window.liveHooks, Graph: window.Graph, Edge, Clock, Laid } }).connect();
})();
