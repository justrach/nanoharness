//! In-page mark layer for loopback web previews. It is installed only while
//! the user has Annotate open on a verified local preview, and keeps marks in
//! the page so hiding and reopening the tools preserves the review.
pub const max_payload_bytes: usize = 256 * 1024;

pub const enable_js =
    \\(() => {
    \\  const key = '__cgAnnotations';
    \\  if (window[key]) { window[key].show(); return; }
    \\  const host = document.createElement('div');
    \\  host.id = '__cg-annotations';
    \\  Object.assign(host.style, {
    \\    position: 'fixed', inset: '0', pointerEvents: 'none', zIndex: '2147483647'
    \\  });
    \\  const shadow = host.attachShadow({ mode: 'open' });
    \\  shadow.innerHTML = `
    \\    <style>
    \\      :host { all: initial; }
    \\      #bar {
    \\        position: fixed; top: 10px; right: 10px; z-index: 2; display: flex;
    \\        flex-wrap: wrap; align-items: center; gap: 4px; max-width: calc(100vw - 20px);
    \\        padding: 5px; border-radius: 10px; background: #161412; color: #f5efe6;
    \\        border: 1px solid rgba(255,255,255,.18); box-shadow: 0 8px 24px rgba(0,0,0,.35);
    \\        font: 11px/1.2 -apple-system, BlinkMacSystemFont, sans-serif; pointer-events: auto;
    \\      }
    \\      button {
    \\        all: unset; box-sizing: border-box; padding: 5px 7px; border-radius: 6px;
    \\        color: #d8d0c5; cursor: pointer; user-select: none;
    \\      }
    \\      button:hover { background: rgba(255,255,255,.10); color: #fff; }
    \\      button.on { background: rgba(232,163,61,.24); color: #ffdca8; }
    \\      #note {
    \\        all: unset; box-sizing: border-box; width: 120px; padding: 5px 7px;
    \\        border-radius: 6px; background: rgba(255,255,255,.10); color: #fff;
    \\        font: 11px/1.2 -apple-system, BlinkMacSystemFont, sans-serif;
    \\      }
    \\      #note::placeholder { color: #a69c90; }
    \\      #note:disabled { opacity: .45; }
    \\      #lines, #marks { position: fixed; inset: 0; pointer-events: none; }
    \\      #lines { overflow: visible; }
    \\      .mark { position: fixed; box-sizing: border-box; pointer-events: auto; cursor: pointer; }
    \\      .comment {
    \\        display: flex; align-items: center; justify-content: center; width: 22px; height: 22px;
    \\        border-radius: 50%; background: #e8a33d; color: #161412; font-weight: 700;
    \\        border: 1px solid #161412; box-shadow: 0 2px 8px rgba(0,0,0,.35);
    \\      }
    \\      .text {
    \\        padding: 2px 5px; border-radius: 4px; background: rgba(22,20,18,.86);
    \\        color: #f5efe6; white-space: nowrap; max-width: 260px; overflow: hidden;
    \\        text-overflow: ellipsis; border: 1px solid rgba(232,163,61,.65);
    \\      }
    \\      .rect {
    \\        border: 2px solid #e8a33d; background: rgba(232,163,61,.12); border-radius: 3px;
    \\      }
    \\      .resolved { opacity: .28; }
    \\      .selected { outline: 2px solid #fff; outline-offset: 2px; }
    \\      .hover { position: fixed; pointer-events: none; border: 1px dashed #e8a33d;
    \\        background: rgba(232,163,61,.08); border-radius: 3px; display: none; }
    \\    </style>
    \\    <div id="bar">
    \\      <button data-tool="comment" title="Comment on an element">Comment</button>
    \\      <button data-tool="text" title="Add a text note">Text</button>
    \\      <button data-tool="rectangle" title="Draw a rectangle">Rect</button>
    \\      <button data-tool="draw" title="Draw freehand">Draw</button>
    \\      <button data-tool="arrow" title="Draw an arrow">Arrow</button>
    \\      <input id="note" placeholder="Selected mark note" disabled>
    \\      <button id="resolve" title="Resolve or reopen the selected mark" disabled>Resolve</button>
    \\      <button id="resolved" title="Select a resolved mark to reopen it" disabled>Resolved</button>
    \\      <button id="delete" title="Delete the selected mark" disabled>Delete</button>
    \\    </div>
    \\    <div class="hover" id="hover"></div>
    \\    <svg id="lines" xmlns="http://www.w3.org/2000/svg">
    \\      <defs><marker id="arrowhead" viewBox="0 0 10 10" refX="9" refY="5"
    \\        markerWidth="6" markerHeight="6" orient="auto-start-reverse">
    \\        <path d="M 0 0 L 10 5 L 0 10 z" fill="#e8a33d"></path>
    \\      </marker></defs>
    \\    </svg>
    \\    <div id="marks"></div>
    \\  `;
    \\  document.documentElement.appendChild(host);
    \\  const bar = shadow.getElementById('bar');
    \\  const note = shadow.getElementById('note');
    \\  const resolve = shadow.getElementById('resolve');
    \\  const resolvedBtn = shadow.getElementById('resolved');
    \\  const del = shadow.getElementById('delete');
    \\  const lines = shadow.getElementById('lines');
    \\  const marksEl = shadow.getElementById('marks');
    \\  const hover = shadow.getElementById('hover');
    \\  const H = window[key] = {
    \\    active: true, tool: 'comment', marks: [], selected: null, nextId: 1, drawing: null,
    \\    listeners: [], markerEls: [],
    \\  };
    \\  const clampText = (s, n) => String(s || '').replace(/\s+/g, ' ').trim().slice(0, n);
    \\  const selectorFor = (el) => {
    \\    if (!el || el.nodeType !== 1) return '';
    \\    if (el.id) return '#' + CSS.escape(el.id);
    \\    const dt = el.getAttribute('data-testid') || el.getAttribute('data-test-id');
    \\    if (dt) return '[data-testid="' + dt.replace(/"/g, '\\"') + '"]';
    \\    const parts = [];
    \\    let cur = el;
    \\    while (cur && cur.nodeType === 1 && parts.length < 4) {
    \\      let seg = cur.tagName.toLowerCase();
    \\      if (cur.id) { parts.unshift('#' + CSS.escape(cur.id)); break; }
    \\      const cls = typeof cur.className === 'string'
    \\        ? cur.className.trim().split(/\s+/).filter(Boolean).slice(0, 2) : [];
    \\      if (cls.length) seg += '.' + cls.map(c => CSS.escape(c)).join('.');
    \\      else if (cur.parentElement) {
    \\        const sibs = [...cur.parentElement.children].filter(c => c.tagName === cur.tagName);
    \\        if (sibs.length > 1) seg += ':nth-of-type(' + (sibs.indexOf(cur) + 1) + ')';
    \\      }
    \\      parts.unshift(seg);
    \\      if (seg === 'body' || seg === 'html') break;
    \\      cur = cur.parentElement;
    \\    }
    \\    return parts.join(' > ');
    \\  };
    \\  const infoFor = (el) => {
    \\    if (!el || el.nodeType !== 1) return null;
    \\    const cs = getComputedStyle(el);
    \\    return {
    \\      selector: selectorFor(el),
    \\      text: clampText(el.innerText || el.getAttribute('aria-label') || '', 200),
    \\      styles: {
    \\        color: cs.color, backgroundColor: cs.backgroundColor,
    \\        fontSize: cs.fontSize, fontWeight: cs.fontWeight,
    \\        padding: cs.padding, borderRadius: cs.borderRadius,
    \\      },
    \\    };
    \\  };
    \\  const docPoint = (ev) => ({
    \\    x: Math.round(ev.clientX + window.scrollX),
    \\    y: Math.round(ev.clientY + window.scrollY),
    \\  });
    \\  const markById = (id) => H.marks.find(m => m.id === id) || null;
    \\  const vp = (m) => {
    \\    if (m.el && m.el.isConnected && m.el.getBoundingClientRect) {
    \\      const r = m.el.getBoundingClientRect();
    \\      return {
    \\        x: r.left + (m.rx || 0) * r.width,
    \\        y: r.top + (m.ry || 0) * r.height,
    \\      };
    \\    }
    \\    return { x: m.x - window.scrollX, y: m.y - window.scrollY };
    \\  };
    \\  const vpEnd = (m) => ({ x: m.endX - window.scrollX, y: m.endY - window.scrollY });
    \\  const syncControls = () => {
    \\    for (const btn of bar.querySelectorAll('[data-tool]')) {
    \\      btn.classList.toggle('on', btn.dataset.tool === H.tool);
    \\    }
    \\    const resolvedCount = H.marks.filter(m => m.resolved).length;
    \\    resolvedBtn.disabled = resolvedCount === 0;
    \\    resolvedBtn.textContent = resolvedCount ? 'Resolved ' + resolvedCount : 'Resolved';
    \\    const m = markById(H.selected);
    \\    note.disabled = !m;
    \\    resolve.disabled = !m;
    \\    del.disabled = !m;
    \\    if (!m) { note.value = ''; resolve.textContent = 'Resolve'; }
    \\    else {
    \\      const next = m.note || '';
    \\      if (note.value !== next) note.value = next;
    \\      resolve.textContent = m.resolved ? 'Reopen' : 'Resolve';
    \\    }
    \\  };
    \\  const select = (id) => {
    \\    H.selected = id;
    \\    syncControls();
    \\    render();
    \\  };
    \\  const render = () => {
    \\    if (!H.active) return;
    \\    lines.setAttribute('viewBox', '0 0 ' + window.innerWidth + ' ' + window.innerHeight);
    \\    lines.setAttribute('width', window.innerWidth);
    \\    lines.setAttribute('height', window.innerHeight);
    \\    marksEl.textContent = '';
    \\    for (const old of [...lines.querySelectorAll('path.mark-line')]) old.remove();
    \\    for (const m of H.marks) {
    \\      if (m.resolved) continue;
    \\      const p = vp(m);
    \\      const q = vpEnd(m);
    \\      const cls = (m.resolved ? ' resolved' : '') + (m.id === H.selected ? ' selected' : '');
    \\      if (m.kind === 'rectangle') {
    \\        const d = document.createElement('div');
    \\        d.className = 'mark rect' + cls;
    \\        d.style.left = Math.min(p.x, q.x) + 'px';
    \\        d.style.top = Math.min(p.y, q.y) + 'px';
    \\        d.style.width = Math.abs(q.x - p.x) + 'px';
    \\        d.style.height = Math.abs(q.y - p.y) + 'px';
    \\        d.addEventListener('pointerdown', ev => { ev.preventDefault(); ev.stopPropagation(); select(m.id); });
    \\        marksEl.appendChild(d);
    \\        continue;
    \\      }
    \\      if (m.kind === 'arrow' || m.kind === 'draw') {
    \\        const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    \\        let d;
    \\        if (m.kind === 'draw') {
    \\          const pts = (m.points || []).map(pt => ({
    \\            x: pt.x - window.scrollX, y: pt.y - window.scrollY,
    \\          }));
    \\          d = pts.map((pt, i) => (i ? 'L' : 'M') + pt.x + ' ' + pt.y).join(' ');
    \\        } else {
    \\          d = 'M' + p.x + ' ' + p.y + ' L' + q.x + ' ' + q.y;
    \\        }
    \\        path.setAttribute('d', d);
    \\        path.setAttribute('fill', 'none');
    \\        path.setAttribute('stroke', m.id === H.selected ? '#fff' : '#e8a33d');
    \\        path.setAttribute('stroke-width', '2');
    \\        path.setAttribute('stroke-linecap', 'round');
    \\        path.setAttribute('stroke-linejoin', 'round');
    \\        path.setAttribute('pointer-events', 'stroke');
    \\        path.style.cursor = 'pointer';
    \\        path.style.opacity = m.resolved ? '.28' : '1';
    \\        if (m.kind === 'arrow') path.setAttribute('marker-end', 'url(#arrowhead)');
    \\        path.addEventListener('pointerdown', ev => { ev.preventDefault(); ev.stopPropagation(); select(m.id); });
    \\        path.classList.add('mark-line');
    \\        lines.appendChild(path);
    \\        continue;
    \\      }
    \\      const d = document.createElement('div');
    \\      d.className = 'mark ' + (m.kind === 'comment' ? 'comment' : 'text') + cls;
    \\      d.style.left = p.x + 'px';
    \\      d.style.top = p.y + 'px';
    \\      if (m.kind === 'comment') {
    \\        d.textContent = String(m.id);
    \\        d.style.transform = 'translate(-50%, -50%)';
    \\        if (m.note) d.title = m.note;
    \\      } else {
    \\        d.textContent = m.note || 'Text';
    \\      }
    \\      d.addEventListener('pointerdown', ev => { ev.preventDefault(); ev.stopPropagation(); select(m.id); });
    \\      marksEl.appendChild(d);
    \\    }
    \\    syncControls();
    \\  };
    \\  const setTool = (tool) => {
    \\    H.tool = tool;
    \\    hover.style.display = 'none';
    \\    render();
    \\  };
    \\  const addMark = (kind, ev, el) => {
    \\    const pt = docPoint(ev);
    \\    const m = {
    \\      id: H.nextId++, kind, note: '', x: pt.x, y: pt.y, endX: pt.x, endY: pt.y,
    \\      resolved: false, element: null, el: null, rx: 0, ry: 0, points: null,
    \\    };
    \\    if ((kind === 'comment' || kind === 'text') && el) {
    \\      const r = el.getBoundingClientRect();
    \\      m.el = el;
    \\      m.rx = r.width > 0 ? (ev.clientX - r.left) / r.width : 0;
    \\      m.ry = r.height > 0 ? (ev.clientY - r.top) / r.height : 0;
    \\      m.element = infoFor(el);
    \\    }
    \\    if (kind === 'draw') m.points = [{ x: pt.x, y: pt.y }];
    \\    H.marks.push(m);
    \\    return m;
    \\  };
    \\  const onToolClick = (ev) => {
    \\    const tool = ev.target.closest && ev.target.closest('[data-tool]');
    \\    if (!tool) return;
    \\    setTool(tool.dataset.tool);
    \\  };
    \\  const onResolve = () => {
    \\    const m = markById(H.selected);
    \\    if (!m) return;
    \\    m.resolved = !m.resolved;
    \\    render();
    \\  };
    \\  const onDelete = () => {
    \\    const ix = H.marks.findIndex(m => m.id === H.selected);
    \\    if (ix < 0) return;
    \\    H.marks.splice(ix, 1);
    \\    H.selected = null;
    \\    render();
    \\  };
    \\  const onResolvedCycle = () => {
    \\    const list = H.marks.filter(m => m.resolved);
    \\    if (!list.length) return;
    \\    const i = list.findIndex(m => m.id === H.selected);
    \\    select(list[(i + 1) % list.length].id);
    \\  };
    \\  const onNote = () => {
    \\    const m = markById(H.selected);
    \\    if (!m) return;
    \\    m.note = note.value;
    \\    render();
    \\  };
    \\  const skipOverlay = (ev) => {
    \\    const path = ev.composedPath ? ev.composedPath() : [];
    \\    return path.includes(host);
    \\  };
    \\  const onMove = (ev) => {
    \\    if (H.drawing) {
    \\      const m = H.drawing;
    \\      const pt = docPoint(ev);
    \\      if (m.kind === 'draw') m.points.push(pt);
    \\      else { m.endX = pt.x; m.endY = pt.y; }
    \\      render();
    \\      return;
    \\    }
    \\    if (H.tool !== 'comment' && H.tool !== 'text') { hover.style.display = 'none'; return; }
    \\    const el = document.elementFromPoint(ev.clientX, ev.clientY);
    \\    if (!el || el === host || host.contains(el)) { hover.style.display = 'none'; return; }
    \\    const r = el.getBoundingClientRect();
    \\    Object.assign(hover.style, {
    \\      display: 'block', left: r.left + 'px', top: r.top + 'px',
    \\      width: r.width + 'px', height: r.height + 'px',
    \\    });
    \\  };
    \\  const onDown = (ev) => {
    \\    if (!H.active || skipOverlay(ev)) return;
    \\    if (ev.button !== undefined && ev.button !== 0) return;
    \\    const tool = H.tool;
    \\    if (tool === 'comment' || tool === 'text') {
    \\      ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
    \\      const hit = document.elementFromPoint(ev.clientX, ev.clientY);
    \\      const target = ev.target && ev.target.nodeType === 1 ? ev.target : null;
    \\      const candidate = hit && hit !== host && !host.contains(hit) ? hit : target;
    \\      const el = candidate && candidate !== host && !host.contains(candidate) ? candidate : null;
    \\      const m = addMark(tool, ev, el);
    \\      setTool('select');
    \\      select(m.id);
    \\      if (tool === 'comment' || tool === 'text') {
    \\        note.focus();
    \\        note.select();
    \\      }
    \\      return;
    \\    }
    \\    if (tool === 'rectangle' || tool === 'arrow' || tool === 'draw') {
    \\      ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
    \\      const m = addMark(tool === 'rectangle' ? 'rectangle' : tool, ev, null);
    \\      H.drawing = m;
    \\      select(m.id);
    \\    }
    \\  };
    \\  const onUp = (ev) => {
    \\    if (!H.drawing) return;
    \\    const m = H.drawing;
    \\    H.drawing = null;
    \\    if (m.kind === 'rectangle' || m.kind === 'arrow') {
    \\      const dx = m.endX - m.x, dy = m.endY - m.y;
    \\      if (Math.abs(dx) < 3 && Math.abs(dy) < 3) {
    \\        H.marks = H.marks.filter(x => x !== m);
    \\        H.selected = null;
    \\        setTool('select');
    \\        return;
    \\      }
    \\    } else if ((m.points || []).length < 2) {
    \\      H.marks = H.marks.filter(x => x !== m);
    \\      H.selected = null;
    \\      setTool('select');
    \\      return;
    \\    }
    \\    setTool('select');
    \\  };
    \\  const onKey = (ev) => {
    \\    if (!H.active) return;
    \\    if (ev.key === 'Escape') {
    \\      if (H.drawing) {
    \\        H.marks = H.marks.filter(x => x !== H.drawing);
    \\        H.drawing = null;
    \\      }
    \\      setTool('select');
    \\      return;
    \\    }
    \\    if ((ev.key === 'Backspace' || ev.key === 'Delete') && H.selected != null &&
    \\        document.activeElement !== note && shadow.activeElement !== note) {
    \\      ev.preventDefault();
    \\      onDelete();
    \\    }
    \\  };
    \\  const bind = (target, name, fn, opts) => {
    \\    target.addEventListener(name, fn, opts);
    \\    H.listeners.push([target, name, fn, opts]);
    \\  };
    \\  bar.addEventListener('click', onToolClick);
    \\  resolve.addEventListener('click', onResolve);
    \\  resolvedBtn.addEventListener('click', onResolvedCycle);
    \\  del.addEventListener('click', onDelete);
    \\  note.addEventListener('input', onNote);
    \\  bind(document, 'pointermove', onMove, true);
    \\  bind(document, 'pointerdown', onDown, true);
    \\  bind(document, 'pointerup', onUp, true);
    \\  bind(document, 'keydown', onKey, true);
    \\  bind(window, 'scroll', render, true);
    \\  bind(window, 'resize', render, true);
    \\  const show = () => {
    \\    H.active = true;
    \\    host.style.display = 'block';
    \\    render();
    \\  };
    \\  const hide = () => {
    \\    H.active = false;
    \\    H.drawing = null;
    \\    hover.style.display = 'none';
    \\    host.style.display = 'none';
    \\  };
    \\  const serialize = () => {
    \\    H.marks = H.marks.filter(m => {
    \\      if (m.resolved) return true;
    \\      const shape = m.kind !== 'comment' && m.kind !== 'text';
    \\      return shape || clampText(m.note || '', 600).length > 0;
    \\    });
    \\    if (H.selected != null && !markById(H.selected)) H.selected = null;
    \\    render();
    \\    const marks = [];
    \\    for (const m of H.marks) {
    \\      if (m.resolved) continue;
    \\      const noteText = clampText(m.note || '', 600);
    \\      const shape = m.kind !== 'comment' && m.kind !== 'text';
    \\      if (!shape && !noteText) continue;
    \\      const p = vp(m), q = vpEnd(m);
    \\      const out = {
    \\        id: m.id, kind: m.kind, note: noteText,
    \\        x: Math.round(p.x), y: Math.round(p.y),
    \\        endX: Math.round(q.x), endY: Math.round(q.y),
    \\      };
    \\      if (m.element) out.element = m.element;
    \\      if (m.points) out.points = m.points.map(pt => ({
    \\        x: Math.round(pt.x - window.scrollX), y: Math.round(pt.y - window.scrollY),
    \\      }));
    \\      marks.push(out);
    \\    }
    \\    return { width: Math.round(window.innerWidth), height: Math.round(window.innerHeight), marks };
    \\  };
    \\  H.show = show;
    \\  H.hide = hide;
    \\  H.serialize = serialize;
    \\  setTool('comment');
    \\})();
;

pub const disable_js = "window.__cgAnnotations && window.__cgAnnotations.hide && window.__cgAnnotations.hide();";
pub const collect_js = "JSON.stringify(window.__cgAnnotations && window.__cgAnnotations.serialize ? window.__cgAnnotations.serialize() : null)";
