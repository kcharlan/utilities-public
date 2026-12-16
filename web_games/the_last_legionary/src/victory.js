// One branch, mirrored around the Legion's winged insignia.
const wreath = `<svg viewBox="0 0 300 138" aria-hidden="true">
  <defs>
    <linearGradient id="laurelGold" x2="0" y2="1">
      <stop stop-color="#fff3bf"/><stop offset="1" stop-color="#efa139"/>
    </linearGradient>
    <g id="branch">
      <path d="M158 133Q38 105 38 27Q44 105 158 133Z"/>
      <path d="M39 43Q26 25 44 1Q48 24 39 43
        M42 57Q24 49 16 22Q35 33 42 57
        M47 69Q40 47 61 27Q59 51 47 69
        M54 80Q26 73 11 49Q38 55 54 80
        M65 92Q53 74 66 49Q72 75 65 92
        M76 101Q43 101 23 79Q51 80 76 101
        M90 109Q69 94 73 71Q87 84 90 109
        M106 116Q76 126 47 105Q75 101 106 116
        M119 121Q96 113 92 91Q112 100 119 121
        M141 126Q120 142 83 129Q107 120 141 126"/>
    </g>
    <path id="honorStar" d="M0-10 2-3 10 0 2 3 0 10-2 3-10 0-2-3Z"/>
  </defs>
  <g fill="url(#laurelGold)">
    <use href="#branch"/><use href="#branch" transform="translate(300) scale(-1 1)"/>
    <use href="#honorStar" x="102" y="28"/><use href="#honorStar" x="134" y="19"/>
    <use href="#honorStar" x="166" y="19"/><use href="#honorStar" x="198" y="28"/>
  </g>
</svg>`;

export function victory(main, { rank, health, max, crest, badges }) {
  main.className = "victory";
  const title = main.querySelector("h2");
  title.insertAdjacentHTML(
    "beforebegin",
    `<div class="honors" aria-hidden="true">${wreath}${crest}</div>
     <div class="chapters">Four chapters complete</div>`,
  );
  main
    .querySelector("nav")
    .insertAdjacentHTML(
      "beforebegin",
      `<div class="final-rank">${rank} <span>${Math.ceil(health)} / ${max} HP</span></div>${badges}`,
    );
}
