// Illustrative SVG map placeholder — no external map tiles or libraries.
// Replace with a real map (and live incident coordinates) when the backend lands.
const clusters = [
  { x: 150, y: 92, n: 2, label: 'Garden Town' },
  { x: 330, y: 130, n: 4, label: 'Model Town', main: true },
  { x: 430, y: 84, n: 1 },
  { x: 452, y: 196, n: 3 },
  { x: 132, y: 204, n: 1 },
];

export default function MapPanel({ tall = false }: { tall?: boolean }) {
  return (
    <div className={tall ? 'map-panel tall' : 'map-panel'}>
      <svg viewBox="0 0 540 280" role="img" aria-label="Illustrative map schematic. Roads, markers, and counts are examples; not live geographic data.">
        <rect width="540" height="280" className="map-bg" />
        {Array.from({ length: 9 }, (_, i) => (
          <line key={`v${i}`} x1={i * 68} y1="0" x2={i * 68 - 40} y2="280" className="map-street" />
        ))}
        {Array.from({ length: 6 }, (_, i) => (
          <line key={`h${i}`} x1="0" y1={i * 56} x2="540" y2={i * 56 + 24} className="map-street" />
        ))}
        <path d="M0 210 C140 190 300 230 540 180" className="map-arterial" />
        <path d="M120 280 C160 180 210 90 300 0" className="map-arterial" />
        <path d="M420 280 C430 190 470 90 540 30" className="map-road" />
        {clusters.map((c) => (
          <g key={`${c.x}-${c.y}`}>
            {c.main && <circle cx={c.x} cy={c.y} r="52" className="map-halo" />}
            <circle cx={c.x} cy={c.y} r={c.main ? 17 : 14} className={c.main ? 'map-pin main' : 'map-pin'} />
            <text x={c.x} y={c.y + 5} textAnchor="middle" className={c.main ? 'map-pin-text main' : 'map-pin-text'}>{c.n}</text>
            {c.label && <text x={c.x} y={c.y - 26} textAnchor="middle" className="map-label">{c.label}</text>}
          </g>
        ))}
      </svg>
      <span className="map-tag">Illustration only · example markers, not live data</span>
    </div>
  );
}
