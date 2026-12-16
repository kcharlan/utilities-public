import { renderStill, portraitPoint } from "./world";
import { clamp } from "./tactics";

// Pan is measured in viewport widths/heights within the magnified image.
export function inspect(main, resume, menu) {
  const view = { scale: 1, x: 0, y: 0 };
  main.className = "inspect";
  main.innerHTML = `<div class="inspection" role="toolbar" aria-label="Paused scene">
    <h2>Paused</h2><button data-action="out" aria-label="Zoom out">−</button>
    <button data-action="reset" title="Reset framing (0)">1×</button>
    <button data-action="in" aria-label="Zoom in">+</button>
    ${portraitPoint("player") ? '<button data-action="player" title="Focus on player (1)">Player <kbd>1</kbd></button><button data-action="opponent" title="Focus on opponent (2)">Rival <kbd>2</kbd></button>' : ""}
    <span>Drag to pan · H hides controls</span>
    <button data-action="menu">Menu <kbd>Esc</kbd></button>
    <button data-action="resume">Resume <kbd>P</kbd></button>
  </div>`;
  const sky = document.querySelector("#sky");
  const toolbar = main.querySelector(".inspection");
  const events = new AbortController();
  const listen = (target, type, fn) =>
    target.addEventListener(type, fn, { signal: events.signal });
  function repaint() {
    view.x = clamp(view.x, 0, view.scale - 1);
    view.y = clamp(view.y, 0, view.scale - 1);
    main.classList.toggle("magnified", view.scale > 1);
    toolbar.querySelector('[data-action="reset"]').textContent =
      Number(view.scale.toFixed(1)) + "×";
    toolbar.querySelector('[data-action="out"]').disabled = view.scale === 1;
    toolbar.querySelector('[data-action="in"]').disabled = view.scale === 5;
    sky.style.transformOrigin = "0 0";
    sky.style.transform = `translate(${-view.x * 100}%,${-view.y * 100}%) scale(${view.scale})`;
    renderStill(view);
  }
  function zoom(scale, x = 0.5, y = 0.5) {
    const next = clamp(scale, 1, 5);
    view.x = ((view.x + x) * next) / view.scale - x;
    view.y = ((view.y + y) * next) / view.scale - y;
    view.scale = next;
    repaint();
  }
  function focus(side) {
    const center = portraitPoint(side);
    if (!center) return;
    view.scale = center[2] ?? 5;
    view.x = center[0] * view.scale - 0.5;
    view.y = center[1] * view.scale - (center[2] ? 0.48 : 0.42);
    repaint();
  }
  function leave(next) {
    events.abort();
    main.classList.remove("magnified");
    sky.style.transform = sky.style.transformOrigin = "";
    renderStill(null);
    next();
  }
  listen(toolbar, "click", (e) => {
    const action = e.target.closest("button")?.dataset.action;
    if (action === "player" || action === "opponent") focus(action);
    if (action === "in") zoom(view.scale + 0.5);
    if (action === "out") zoom(view.scale - 0.5);
    if (action === "reset") zoom(1);
    if (action === "resume") leave(resume);
    if (action === "menu") leave(menu);
  });
  listen(main, "wheel", (e) => {
    e.preventDefault();
    zoom(
      view.scale * Math.exp(-e.deltaY * 0.002),
      e.clientX / innerWidth,
      e.clientY / innerHeight,
    );
  });
  let drag;
  listen(main, "pointerdown", (e) => {
    if (e.target !== main) return;
    main.setPointerCapture(e.pointerId);
    drag = { x: e.clientX, y: e.clientY, originalX: view.x, originalY: view.y };
  });
  listen(main, "pointermove", (e) => {
    if (!drag || !main.hasPointerCapture(e.pointerId)) return;
    view.x = drag.originalX + (drag.x - e.clientX) / innerWidth;
    view.y = drag.originalY + (drag.y - e.clientY) / innerHeight;
    repaint();
  });
  listen(main, "lostpointercapture", () => {
    drag = null;
  });
  listen(main, "dblclick", (e) => {
    if (e.target === main)
      zoom(
        view.scale === 1 ? 2.5 : 1,
        e.clientX / innerWidth,
        e.clientY / innerHeight,
      );
  });
  repaint();
  return (code) => {
    if (code === "KeyP") leave(resume);
    if (code === "Escape") leave(menu);
    if (code === "KeyH") toolbar.hidden = !toolbar.hidden;
    if (code === "Equal" || code === "NumpadAdd") zoom(view.scale + 0.5);
    if (code === "Minus" || code === "NumpadSubtract") zoom(view.scale - 0.5);
    if (code === "Digit1") focus("player");
    if (code === "Digit2") focus("opponent");
    if (code === "Digit0") zoom(1);
    if (code.startsWith("Arrow")) {
      view.x += 0.1 * ((code === "ArrowRight") - (code === "ArrowLeft"));
      view.y += 0.1 * ((code === "ArrowDown") - (code === "ArrowUp"));
      repaint();
    }
  };
}
