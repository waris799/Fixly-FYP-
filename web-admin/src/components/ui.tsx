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

/** Labelled no-photo state until report photos are wired. Category-neutral:
 *  it must never imply a detection, a category, or a repaired scene. */
export function EvidencePhoto({ label, repaired = false }: { label: string; repaired?: boolean }) {
  return (
    <figure className={repaired ? 'evidence repaired' : 'evidence'}>
      <svg viewBox="0 0 400 240" role="img" aria-label={label}>
        <rect width="400" height="240" fill="#eef1ee" />
        <rect x="24" y="24" width="352" height="192" fill="none"
          stroke="#9aa79e" strokeWidth="2" strokeDasharray="8 6" rx="10" />
        <circle cx="200" cy="104" r="20" fill="none" stroke="#7d8b81" strokeWidth="3" />
        <path d="M168 148 L190 124 L206 138 L218 128 L234 148 Z" fill="#7d8b81" />
        <text x="200" y="186" textAnchor="middle" fontSize="15" fontWeight="700" fill="#42544a">
          No photo attached
        </text>
      </svg>
      <figcaption>{label}</figcaption>
    </figure>
  );
}

export function PrimaryButton({ children, onClick }: { children: ReactNode; onClick?: () => void }) {
  return <button type="button" className="btn-primary" onClick={onClick}>{children}</button>;
}

export function GhostButton({ children, onClick }: { children: ReactNode; onClick?: () => void }) {
  return <button type="button" className="btn-ghost" onClick={onClick}>{children}</button>;
}
