import type { ReactNode } from 'react';
import Icon from './Icon';

export function PageHeader({ title, subtitle, action }: {
  title: string; subtitle: string; action?: ReactNode;
}) {
  return (
    <div className="page-header">
      <div>
        <h1>{title}</h1>
        <p>{subtitle}</p>
      </div>
      {action}
    </div>
  );
}

export function Panel({ title, subtitle, children, className = '' }: {
  title?: string; subtitle?: string; children: ReactNode; className?: string;
}) {
  return (
    <section className={`panel ${className}`}>
      {title && <h2>{title}</h2>}
      {subtitle && <p className="panel-sub">{subtitle}</p>}
      {children}
    </section>
  );
}

export function Toolbar({ placeholder, searchValue, onSearchChange }: {
  placeholder: string;
  searchValue?: string;
  onSearchChange?: (value: string) => void;
}) {
  return (
    <div className="toolbar">
      <label className="search">
        <Icon name="search" size={17} />
        <input type="search" placeholder={placeholder} aria-label={placeholder}
          value={searchValue} onChange={(e) => onSearchChange?.(e.target.value)} />
      </label>
    </div>
  );
}

export function Facts({ rows }: { rows: [string, ReactNode][] }) {
  return (
    <dl className="facts">
      {rows.map(([k, v]) => (
        <div key={k}><dt>{k}</dt><dd>{v}</dd></div>
      ))}
    </dl>
  );
}

/** CSS/SVG stand-in for report evidence photos until storage is wired. */
export function EvidencePhoto({ label, repaired = false }: { label: string; repaired?: boolean }) {
  return (
    <figure className={repaired ? 'evidence repaired' : 'evidence'}>
      <svg viewBox="0 0 400 240" role="img" aria-label={`Illustration only; not an evidence photo. ${label}`}>
        <rect width="400" height="240" fill="#5b605c" />
        <polygon points="40,240 165,60 235,60 360,240" fill="#6d726d" />
        <line x1="200" y1="240" x2="200" y2="70" stroke="#e8e2c8" strokeWidth="5" strokeDasharray="16 12" />
        {!repaired && <ellipse cx="200" cy="180" rx="72" ry="34" fill="#2e2b28" />}
        {!repaired && <rect x="118" y="132" width="164" height="92" fill="none" stroke="#d8f780" strokeWidth="3" rx="6" />}
        {!repaired && (
          <g>
            <rect x="118" y="108" width="86" height="24" fill="#d8f780" rx="5" />
            <text x="128" y="125" fontSize="14" fontWeight="700" fill="#142c24">Pothole</text>
          </g>
        )}
      </svg>
      <figcaption><strong>Illustration only — not an evidence photo.</strong> {label}</figcaption>
    </figure>
  );
}

export function PrimaryButton({ children, onClick }: { children: ReactNode; onClick?: () => void }) {
  return <button type="button" className="btn-primary" onClick={onClick}>{children}</button>;
}

export function GhostButton({ children, onClick }: { children: ReactNode; onClick?: () => void }) {
  return <button type="button" className="btn-ghost" onClick={onClick}>{children}</button>;
}
