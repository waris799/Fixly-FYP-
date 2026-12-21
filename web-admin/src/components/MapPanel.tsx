import type { LiveReport } from '../reports';

// Relative-position plot of real report coordinates. There is no basemap:
// pins are placed from latitude/longitude only, grouped by locality, and
// the panel says so. Reports without coordinates are never given a pin;
// with no coordinates at all the panel is an honest list-only state.
type MapReport = Pick<LiveReport, 'id' | 'locality' | 'latitude' | 'longitude' | 'status'>;

interface PinGroup {
  locality: string;
  count: number;
  latitude: number;
  longitude: number;
}

function groupPins(reports: MapReport[]): PinGroup[] {
  const groups = new Map<string, PinGroup & { latSum: number; lngSum: number }>();
  for (const report of reports) {
    if (report.status === 'verified') continue;
    if (report.latitude === null || report.longitude === null) continue;
    const locality = report.locality || 'Unknown locality';
    const group = groups.get(locality) ?? {
      locality, count: 0, latitude: 0, longitude: 0, latSum: 0, lngSum: 0,
    };
    group.count += 1;
    group.latSum += report.latitude;
    group.lngSum += report.longitude;
    groups.set(locality, group);
  }
  return [...groups.values()]
    .map((g) => ({
      locality: g.locality, count: g.count,
      latitude: g.latSum / g.count, longitude: g.lngSum / g.count,
    }))
    .sort((a, b) => b.count - a.count);
}

export default function MapPanel({ tall = false, reports = [] }: {
  tall?: boolean; reports?: MapReport[];
}) {
  const pins = groupPins(reports);
  const located = pins.reduce((sum, p) => sum + p.count, 0);
  if (pins.length === 0) {
    return (
      <div className={tall ? 'map-panel tall' : 'map-panel'}>
        <p className="empty-state">
          No report coordinates available yet — open reports are listed by locality, not plotted.
        </p>
        <span className="map-tag">List only · no coordinates yet</span>
      </div>
    );
  }
  const lats = pins.map((p) => p.latitude);
  const lngs = pins.map((p) => p.longitude);
  const minLat = Math.min(...lats); const maxLat = Math.max(...lats);
  const minLng = Math.min(...lngs); const maxLng = Math.max(...lngs);
  const project = (p: PinGroup) => ({
    x: maxLng === minLng ? 270 : 60 + ((p.longitude - minLng) / (maxLng - minLng)) * 420,
    y: maxLat === minLat ? 140 : 240 - ((p.latitude - minLat) / (maxLat - minLat)) * 200,
  });
  return (
    <div className={tall ? 'map-panel tall' : 'map-panel'}>
      <svg viewBox="0 0 540 280" role="img"
        aria-label={`Relative positions of ${located} located open reports grouped by locality`}>
        <rect width="540" height="280" className="map-bg" />
        {pins.map((p, i) => {
          const { x, y } = project(p);
          const main = i === 0;
          return (
            <g key={p.locality}>
              <circle cx={x} cy={y} r={main ? 17 : 14} className={main ? 'map-pin main' : 'map-pin'} />
              <text x={x} y={y + 5} textAnchor="middle"
                className={main ? 'map-pin-text main' : 'map-pin-text'}>{p.count}</text>
              <text x={x} y={y - 26} textAnchor="middle" className="map-label">{p.locality}</text>
            </g>
          );
        })}
      </svg>
      <span className="map-tag">Live report coordinates · relative positions, no basemap</span>
    </div>
  );
}
