"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";

// Abas da área do Agente: números de uso, conversas do WhatsApp (com intervenção do gestor) e
// perguntas ao banco. Substituem o simulador do WhatsApp (15/12/2026).
const ABAS = [
  { href: "/gestor/agente", label: "Engajamento" },
  { href: "/gestor/agente/conversas", label: "Conversas" },
  { href: "/gestor/agente/perguntas", label: "Perguntas" },
];

export function AgenteAbas() {
  const pathname = usePathname();
  return (
    <nav aria-label="Seções do Agente" className="flex gap-1 overflow-x-auto px-4 pt-4 sm:px-6">
      {ABAS.map((a) => {
        const ativa = pathname === a.href;
        return (
          <Link
            key={a.href}
            href={a.href}
            aria-current={ativa ? "page" : undefined}
            className={`whitespace-nowrap rounded-full px-4 py-2 text-sm font-medium ${
              ativa
                ? "bg-agente text-white"
                : "bg-agente-tint text-agente-ink hover:bg-agente/20"
            }`}
          >
            {a.label}
          </Link>
        );
      })}
    </nav>
  );
}
