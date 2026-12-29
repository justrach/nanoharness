// A separate, noninteractive layer keeps the one-shot picker's lifetime
// independent of the selections in the draft. No note text enters the page.
if (!window.__cgInspectMarks) {
  let picked, layer, resize, changes, frame;
  const marks = new Map();
  const position = () => {
    frame = 0;
    for (const mark of marks.values()) {
      if (!mark.el?.isConnected) {
        // Frameworks can replace the picked node. Do not guess when several
        // elements match, or a shortened selector is no longer valid CSS.
        try {
          const hits = document.querySelectorAll(mark.selector);
          mark.el = hits.length === 1 ? hits[0] : null;
          if (mark.el) resize.observe(mark.el);
        } catch (_) { mark.el = null; }
      }
      const r = mark.el?.getBoundingClientRect();
      mark.box.hidden = !r || !r.width || !r.height;
      if (mark.box.hidden) continue;
      Object.assign(mark.box.style, {
        left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px'
      });
      mark.badge.style.top = r.top < 21 ? '0' : '-19px';
    }
  };
  const schedule = () => { if (!frame) frame = requestAnimationFrame(position); };
  const mount = () => {
    layer = document.createElement('div');
    layer.id = '__cg-inspect-marks';
    layer.style.cssText = 'all:initial;position:fixed;inset:0;pointer-events:none;z-index:2147483645';
    layer.setAttribute('aria-hidden', 'true');
    layer.attachShadow({mode:'open'});
    document.documentElement.appendChild(layer);
    resize = new ResizeObserver(schedule);
    changes = new MutationObserver(schedule);
    changes.observe(document.documentElement, {subtree:true, childList:true, attributes:true});
    window.addEventListener('scroll', schedule, true);
    window.addEventListener('resize', schedule);
  };
  const clear = () => {
    marks.clear();
    changes?.disconnect();
    resize?.disconnect();
    layer?.remove();
    layer = null;
    window.removeEventListener('scroll', schedule, true);
    window.removeEventListener('resize', schedule);
    cancelAnimationFrame(frame);
    frame = 0;
  };
  window.addEventListener('pagehide', clear);
  window.__cgInspectMarks = {
    picked(el) { picked = new WeakRef(el); },
    paint(items) {
      if (!items.length) return clear();
      if (!layer) mount();
      for (const [number, mark] of marks) {
        if (items.some(item => item.number === number)) continue;
        if (mark.el) resize.unobserve(mark.el);
        mark.box.remove();
        marks.delete(number);
      }
      for (const {number, selector, highlighted} of items) {
        let mark = marks.get(number);
        if (!mark) {
          const box = document.createElement('div');
          const badge = document.createElement('span');
          box.style.cssText = 'position:absolute;box-sizing:border-box;border-radius:4px';
          badge.style.cssText = 'position:absolute;left:0;min-width:18px;text-align:center;border-radius:5px;background:#ffbc52;color:#23190e;font:600 12px/18px system-ui;font-variant-numeric:tabular-nums';
          badge.textContent = String(number);
          box.appendChild(badge);
          layer.shadowRoot.appendChild(box);
          const el = picked?.deref();
          picked = null;
          if (el) resize.observe(el);
          mark = {el, selector, box, badge};
          marks.set(number, mark);
        }
        Object.assign(mark.box.style, {
          outline: highlighted ? '3px solid #ffbc52' : '1px solid #e8a33d',
          background: highlighted ? 'rgba(255,188,82,.28)' : 'transparent',
          zIndex: highlighted ? '1' : '0'
        });
      }
      cancelAnimationFrame(frame);
      position();
    }
  };
}
