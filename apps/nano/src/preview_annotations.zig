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
    \\      :host { all: initial; font: 13px/1.4 -apple-system, BlinkMacSystemFont, sans-serif; }
    \\      [hidden] { display: none !important; }
    \\      :host([data-capturing]) :is(#bar, #editor, #hover) { visibility: hidden; }
    \\      #bar, #editor {
    \\        position: fixed; z-index: 2; pointer-events: auto; box-sizing: border-box;
    \\        background: #211f1e; color: #f9f7f5; border: 1px solid #ffffff24;
    \\        border-radius: 12px; box-shadow: 0 5px 20px #130d0633, 0 1px 3px #130d0633;
    \\        transform-origin: top left; transform: scale(var(--cg-scale, 1));
    \\      }
    \\      #bar {
    \\        bottom: 12px; left: 50%; transform-origin: bottom center;
    \\        transform: translateX(-50%) scale(var(--cg-scale, 1));
    \\        display: flex; flex-wrap: wrap; justify-content: center; align-items: center; gap: 2px;
    \\        width: max-content; max-width: var(--cg-width, calc(100vw - 16px)); padding: 4px;
    \\      }
    \\      #editor { z-index: 3; width: min(286px, var(--cg-width, calc(100vw - 16px))); padding: 10px; }
    \\      #heading, #actions { display: flex; gap: 6px; align-items: center; }
    \\      #heading { padding: 0 3px 8px; font-size: 12px; font-weight: 600; white-space: nowrap; }
    \\      #target { overflow: hidden; text-overflow: ellipsis; color: #c7beb5; font: 11px ui-monospace, monospace; }
    \\      #actions { margin-top: 8px; }
    \\      #delete { margin-right: auto; }
    \\      #done { background: #ffad52; color: #251907; padding-inline: 12px; font-weight: 600; }
    \\      #done:hover { background: #ffbe75; }
    \\      button {
    \\        all: unset; box-sizing: border-box; padding: 6px 8px; min-height: 32px; border-radius: 7px;
    \\        font-size: 12px; font-weight: 500; color: #e4ded7; cursor: pointer; user-select: none;
    \\      }
    \\      button:hover { background: rgba(255,255,255,.10); color: #fff; }
    \\      button.on { background: rgba(232,163,61,.24); color: #ffdca8; }
    \\      #note {
    \\        display: block; width: 100%; min-width: 0; box-sizing: border-box; resize: none;
    \\        padding: 8px 10px; border: 1px solid #ffffff1a; border-radius: 7px;
    \\        font: 14px/1.4 -apple-system, BlinkMacSystemFont, sans-serif; background: #353230; color: #fff;
    \\      }
    \\      #note::placeholder { color: #a69c90; }
    \\      #note:focus, button:focus-visible { outline: 1px solid #ffad52; outline-offset: 1px; }
    \\      #lines, #marks { position: fixed; inset: 0; pointer-events: none; }
    \\      #lines { overflow: visible; }
    \\      .mark { position: fixed; box-sizing: border-box; pointer-events: auto; cursor: pointer; }
    \\      .comment {
    \\        display: flex; align-items: center; justify-content: center; width: 26px; height: 26px;
    \\        border-radius: 50%; background: #ffad52; color: #161412; font: 700 13px -apple-system, sans-serif;
    \\        border: 2px solid white; box-shadow: 0 2px 8px rgba(0,0,0,.35);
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
    \\      <button id="resolved" title="Select a resolved mark to reopen it" hidden>Resolved</button>
    \\    </div>
    \\    <div id="editor" role="group" aria-label="Annotation" hidden>
    \\      <div id="heading"><span id="number"></span><span id="target"></span></div>
    \\      <textarea id="note" aria-label="Annotation note" rows="3" maxlength="600" placeholder="What should change?"></textarea>
    \\      <div id="actions">
    \\        <button id="delete">Delete</button>
    \\        <button id="resolve">Resolve</button>
    \\        <button id="done" title="Finish note (Return)">Done</button>
    \\      </div>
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
    \\  const editor = shadow.getElementById('editor');
    \\  const note = shadow.getElementById('note');
    \\  const resolve = shadow.getElementById('resolve');
    \\  const resolvedBtn = shadow.getElementById('resolved');
    \\  const del = shadow.getElementById('delete');
    \\  const lines = shadow.getElementById('lines');
    \\  const marksEl = shadow.getElementById('marks');
    \\  const hover = shadow.getElementById('hover');
    \\  const H = window[key] = {
    \\    active: true, tool: 'comment', marks: [], selected: null, nextId: 1, drawing: null,
    \\    listeners: [], scale: 1,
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
++ "\n" ++ @import("preview_source.zig").source_js ++ "\n" ++
    \\  const infoFor = (el) => {
    \\    if (!el || el.nodeType !== 1) return null;
    \\    const cs = getComputedStyle(el);
    \\    return {
    \\      selector: selectorFor(el),
    \\      source: sourceFor(el),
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
    \\      btn.setAttribute('aria-pressed', String(btn.dataset.tool === H.tool));
    \\    }
    \\    const resolvedCount = H.marks.filter(m => m.resolved).length;
    \\    resolvedBtn.hidden = resolvedCount === 0;
    \\    resolvedBtn.textContent = resolvedCount ? 'Resolved ' + resolvedCount : 'Resolved';
    \\    const m = markById(H.selected);
    \\    editor.hidden = !m || !!H.drawing;
    \\    if (editor.hidden) return;
    \\    if (note.value !== m.note) note.value = m.note;
    \\    shadow.getElementById('number').textContent = (m.kind === 'comment' ? 'Comment ' : 'Note ') + m.id;
    \\    shadow.getElementById('target').textContent = m.element?.selector || m.kind;
    \\    resolve.textContent = m.resolved ? 'Reopen' : 'Resolve';
    \\    const p = vp(m), gap = 21 * H.scale, inset = 8 * H.scale;
    \\    const {width, height} = editor.getBoundingClientRect();
    \\    // Keep small targets such as links and buttons fully visible.
    \\    const r = m.el?.isConnected && m.el.getBoundingClientRect();
    \\    const small = r && r.height < 96 * H.scale;
    \\    const below = small ? Math.max(p.y + gap, r.bottom + inset) : p.y + gap;
    \\    const above = (small ? Math.min(p.y - gap, r.top - inset) : p.y - gap) - height;
    \\    const top = below + height <= bar.getBoundingClientRect().top - inset || above < inset ? below : above;
    \\    editor.style.left = Math.max(inset, Math.min(p.x - width/2, innerWidth - width - inset)) + 'px';
    \\    editor.style.top = Math.max(inset, Math.min(top, innerHeight - height - inset)) + 'px';
    \\  };
    \\  const finishNote = () => {
    \\    const m = markById(H.selected);
    \\    if (m && (m.kind === 'comment' || m.kind === 'text') && !m.note.trim()) {
    \\      H.marks = H.marks.filter(x => x !== m);
    \\    }
    \\    H.selected = null;
    \\  };
    \\  const select = (id) => {
    \\    if (H.selected !== id) finishNote();
    \\    H.selected = id;
    \\    if (!H.drawing) H.tool = 'select';
    \\    hover.style.display = 'none';
    \\    render();
    \\    if (!editor.hidden) note.focus({preventScroll:true});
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
    \\        d.style.transform = 'translate(-50%, -50%) scale(var(--cg-scale, 1))';
    \\        if (m.note) d.title = m.note;
    \\      } else {
    \\        d.textContent = m.note || 'Text';
    \\      }
    \\      d.tabIndex = 0;
    \\      d.setAttribute('role', 'button');
    \\      d.setAttribute('aria-label', 'Edit note ' + m.id + ': ' + m.note);
    \\      d.addEventListener('keydown', ev => {
    \\        if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); select(m.id); }
    \\      });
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
    \\    finishNote();
    \\    setTool(tool.dataset.tool);
    \\  };
    \\  const onResolve = () => {
    \\    const m = markById(H.selected);
    \\    if (!m) return;
    \\    m.resolved = !m.resolved;
    \\    if (m.resolved) finishNote();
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
    \\    if (!H.active) return;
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
    \\  // A canceled pointerdown can still produce a click after the tool returns to select.
    \\  let markPress = false;
    \\  const onClick = (ev) => {
    \\    if (!H.active || !markPress) return;
    \\    markPress = false;
    \\    if (skipOverlay(ev)) return;
    \\    ev.preventDefault();
    \\    ev.stopImmediatePropagation();
    \\  };
    \\  const onDown = (ev) => {
    \\    if (!H.active) return;
    \\    markPress = false;
    \\    if (skipOverlay(ev) || (ev.button !== undefined && ev.button !== 0)) return;
    \\    const tool = H.tool;
    \\    markPress = tool !== 'select' || H.selected != null;
    \\    if (tool === 'select' && H.selected != null) {
    \\      ev.preventDefault(); ev.stopImmediatePropagation();
    \\      finishNote();
    \\      render();
    \\      return;
    \\    }
    \\    if (tool === 'comment' || tool === 'text') {
    \\      ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
    \\      const el = ev.target?.nodeType === 1 ? ev.target : document.elementFromPoint(ev.clientX, ev.clientY);
    \\      const m = addMark(tool, ev, el);
    \\      setTool('select');
    \\      select(m.id);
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
    \\    if (!H.active) return;
    \\    if (markPress && !skipOverlay(ev)) ev.stopImmediatePropagation();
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
    \\  const done = () => {
    \\    const pin = markById(H.selected)?.kind === 'comment';
    \\    finishNote();
    \\    setTool(pin ? 'comment' : 'select');
    \\  };
    \\  const onKey = (ev) => {
    \\    if (!H.active || ev.isComposing) return;
    \\    if (shadow.activeElement === note && ev.key === 'Enter' && !ev.shiftKey) {
    \\      ev.preventDefault(); ev.stopImmediatePropagation(); done(); return;
    \\    }
    \\    if (ev.key === 'Escape') {
    \\      ev.preventDefault(); ev.stopImmediatePropagation();
    \\      finishNote();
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
    \\  shadow.getElementById('done').addEventListener('click', done);
    \\  bind(document, 'pointermove', onMove, true);
    \\  bind(document, 'pointerdown', onDown, true);
    \\  bind(document, 'pointerup', onUp, true);
    \\  bind(document, 'pointercancel', () => { if (H.active) markPress = false; }, true);
    \\  bind(window, 'click', onClick, true);
    \\  bind(document, 'keydown', onKey, true);
    \\  bind(window, 'scroll', render, true);
    \\  // A desktop breakpoint can be fitted into a narrow pane. Keep controls
    \\  // at their native size while the annotated page scales underneath.
    \\  H.setScale = scale => {
    \\    H.scale = scale;
    \\    host.style.setProperty('--cg-scale', String(scale));
    \\    host.style.setProperty('--cg-width', Math.max(0, innerWidth / scale - 16) + 'px');
    \\    render();
    \\  };
    \\  bind(window, 'resize', () => H.setScale(H.scale), true);
    \\  const show = () => {
    \\    host.removeAttribute('data-capturing');
    \\    H.active = true;
    \\    host.style.display = 'block';
    \\    render();
    \\  };
    \\  const hide = () => {
    \\    H.active = false;
    \\    markPress = false;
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
    \\      if (m.element) out.element = m.el?.isConnected ? infoFor(m.el) : m.element;
    \\      if (m.points) out.points = m.points.map(pt => ({
    \\        x: Math.round(pt.x - window.scrollX), y: Math.round(pt.y - window.scrollY),
    \\      }));
    \\      marks.push(out);
    \\    }
    \\    return { width: Math.round(window.innerWidth), height: Math.round(window.innerHeight), marks };
    \\  };
    \\  H.show = show;
    \\  H.hide = hide;
    \\  H.capture = () => {
    \\    const data = serialize();
    \\    if (!data.marks.length) return null;
    \\    const payload = JSON.stringify(data);
    \\    host.setAttribute('data-capturing', '');
    \\    return payload;
    \\  };
    \\  H.restore = () => host.removeAttribute('data-capturing');
    \\  setTool('comment');
    \\})();
;

pub const disable_js = "window.__cgAnnotations && window.__cgAnnotations.hide && window.__cgAnnotations.hide();";
pub const collect_js = "window.__cgAnnotations?.capture()";
pub const restore_js = "window.__cgAnnotations?.restore()";
