"use client";

import { useEffect, useRef, useState, useTransition } from "react";
import { perguntarAoBanco } from "./actions";
import type { ConsultaFeita } from "@/lib/gestor-perguntas";

const CAMPO_CLASSES =
  "rounded-md border border-black/[.08] bg-zinc-100 px-4 py-2.5 text-base text-black outline-none focus:border-black/40 dark:border-white/[.145] dark:bg-white/[.08] dark:text-zinc-50 dark:focus:border-white/40";

const EXEMPLOS = [
  "Quais fazendas têm kit de inseminação sem abastecer o botijão há mais de 60 dias?",
  "Quais fazendas não lançam leite há mais de 7 dias?",
  "Qual a taxa de concepção das doses do programa por fazenda?",
  "Quantas mensagens o agente recebeu esta semana e quais fazendas mais usaram?",
];

type Turno = { pergunta: string; resposta: string | null; consultas: ConsultaFeita[]; erro: string | null };

export function PerguntasClient({ iaConfigurada }: { iaConfigurada: boolean }) {
  const [turnos, setTurnos] = useState<Turno[]>([]);
  const [texto, setTexto] = useState("");
  const [pensando, startTransition] = useTransition();
  const fim = useRef<HTMLDivElement>(null);

  useEffect(() => {
    fim.current?.scrollIntoView({ block: "end" });
  }, [turnos.length, pensando]);

  function perguntar(pergunta: string) {
    const p = pergunta.trim();
    if (!p || pensando) return;
    // a conversa anterior vai junto (só as respondidas): permite "e dessas, quais são de Tauá?"
    const anteriores = turnos
      .filter((t) => t.resposta)
      .map((t) => ({ pergunta: t.pergunta, resposta: t.resposta as string }));
    setTurnos((ts) => [...ts, { pergunta: p, resposta: null, consultas: [], erro: null }]);
    setTexto("");
    startTransition(async () => {
      const r = await perguntarAoBanco(p, anteriores);
      setTurnos((ts) =>
        ts.map((t, i) =>
          i === ts.length - 1
            ? { ...t, resposta: r.texto ?? null, consultas: r.consultas ?? [], erro: r.error ?? null }
            : t,
        ),
      );
    });
  }

  return (
    <div className="flex flex-1 flex-col gap-4 p-4 sm:p-6">
      <div>
        <h1 className="text-2xl font-bold tracking-tight text-black sm:text-3xl dark:text-zinc-50">
          Perguntas ao banco
        </h1>
        <p className="text-zinc-600 dark:text-zinc-400">
          Pergunte em português sobre as fazendas, o rebanho, o programa ou o WhatsApp. A IA consulta o banco
          (só leitura: não muda nada) e responde. Confira números importantes: dá pra ver as consultas
          que ela fez em cada resposta.
        </p>
      </div>

      {!iaConfigurada && (
        <p className="rounded-2xl bg-alerta-tint p-4 text-sm text-alerta-ink">
          Falta a OPENAI_API_KEY no servidor: sem ela não dá pra responder.
        </p>
      )}

      {turnos.length === 0 && (
        <div className="flex flex-col gap-2">
          <p className="text-sm font-medium text-black dark:text-zinc-50">Exemplos</p>
          {EXEMPLOS.map((e) => (
            <button
              key={e}
              type="button"
              onClick={() => perguntar(e)}
              disabled={pensando || !iaConfigurada}
              className="rounded-2xl border border-black/[.08] p-3 text-left text-sm text-zinc-700 hover:bg-agente-tint disabled:opacity-50 dark:border-white/[.145] dark:text-zinc-300"
            >
              {e}
            </button>
          ))}
        </div>
      )}

      <div className="flex flex-col gap-4">
        {turnos.map((t, i) => (
          <div key={i} className="flex flex-col gap-2">
            <div className="max-w-[85%] self-end whitespace-pre-wrap rounded-2xl bg-agente-tint px-3 py-2 text-sm text-black dark:text-zinc-50">
              {t.pergunta}
            </div>
            <div className="max-w-[95%] self-start rounded-2xl border border-black/[.08] px-3 py-2 text-sm dark:border-white/[.145]">
              {t.resposta === null && !t.erro && <p className="text-zinc-500">Consultando o banco...</p>}
              {t.erro && <p className="text-red-600">{t.erro}</p>}
              {t.resposta && <p className="whitespace-pre-wrap text-black dark:text-zinc-50">{t.resposta}</p>}
              {t.consultas.length > 0 && (
                <details className="mt-2 text-xs text-zinc-600 dark:text-zinc-400">
                  <summary className="cursor-pointer">
                    {t.consultas.length === 1 ? "1 consulta ao banco" : `${t.consultas.length} consultas ao banco`}
                  </summary>
                  <ol className="mt-2 flex flex-col gap-2">
                    {t.consultas.map((c, j) => (
                      <li key={j}>
                        {c.motivo && <p className="font-medium">{c.motivo}</p>}
                        <pre className="overflow-x-auto whitespace-pre-wrap rounded bg-zinc-100 p-2 font-mono dark:bg-white/[.06]">
                          {c.sql}
                        </pre>
                        <p>{c.erro ? `Erro: ${c.erro}` : `${c.linhas} linha${c.linhas === 1 ? "" : "s"}`}</p>
                      </li>
                    ))}
                  </ol>
                </details>
              )}
            </div>
          </div>
        ))}
        <div ref={fim} />
      </div>

      <form
        onSubmit={(e) => {
          e.preventDefault();
          perguntar(texto);
        }}
        className="flex flex-col gap-2 sm:flex-row"
      >
        <textarea
          value={texto}
          onChange={(e) => setTexto(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.shiftKey) {
              e.preventDefault();
              perguntar(texto);
            }
          }}
          rows={2}
          maxLength={2000}
          placeholder="Ex.: quais fazendas estão com diagnóstico de prenhez atrasado?"
          aria-label="Pergunta"
          className={`${CAMPO_CLASSES} flex-1 resize-y`}
        />
        <div className="flex gap-2">
          <button
            type="submit"
            disabled={pensando || !texto.trim() || !iaConfigurada}
            className="flex-1 rounded-md bg-agente px-4 py-2.5 font-medium text-white disabled:opacity-50"
          >
            {pensando ? "Consultando..." : "Perguntar"}
          </button>
          {turnos.length > 0 && (
            <button
              type="button"
              disabled={pensando}
              onClick={() => setTurnos([])}
              className="rounded-md border border-black/[.15] px-4 py-2.5 text-sm text-zinc-700 disabled:opacity-50 dark:border-white/[.2] dark:text-zinc-300"
            >
              Limpar
            </button>
          )}
        </div>
      </form>
    </div>
  );
}
