"use client";

import { useEffect, useRef, useState, useTransition } from "react";
import Link from "next/link";
import { enviarMensagemSimulada, lerConversaSimulada, type MensagemSimulada } from "./actions";

export type NumeroSimulavel = { telefone: string; fazenda: string };

const CAMPO_CLASSES =
  "rounded-md border border-black/[.08] bg-zinc-100 px-4 py-2.5 text-base text-black outline-none focus:border-black/40 dark:border-white/[.145] dark:bg-white/[.08] dark:text-zinc-50 dark:focus:border-white/40";

const hora = new Intl.DateTimeFormat("pt-BR", {
  timeZone: "America/Fortaleza",
  day: "2-digit",
  month: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
});

export function SimuladorClient({ numeros }: { numeros: NumeroSimulavel[] }) {
  const inicial = numeros.find((n) => /teste/i.test(n.fazenda)) ?? numeros[0];
  const [telefone, setTelefone] = useState(inicial?.telefone ?? "");
  const [mensagens, setMensagens] = useState<MensagemSimulada[]>([]);
  const [texto, setTexto] = useState("");
  const [erro, setErro] = useState<string | null>(null);
  const [enviando, startEnvio] = useTransition();
  const fim = useRef<HTMLDivElement>(null);

  // a resposta chega alguns segundos depois (fila): a conversa é relida a cada 2 s
  useEffect(() => {
    if (!telefone) return;
    let vivo = true;
    const ler = async () => {
      const lidas = await lerConversaSimulada(telefone);
      if (vivo) setMensagens(lidas);
    };
    const primeira = setTimeout(ler, 0);
    const id = setInterval(ler, 2000);
    return () => {
      vivo = false;
      clearTimeout(primeira);
      clearInterval(id);
    };
  }, [telefone]);

  useEffect(() => {
    fim.current?.scrollIntoView({ block: "end" });
  }, [mensagens.length]);

  function enviar(e: React.FormEvent) {
    e.preventDefault();
    setErro(null);
    const t = texto;
    startEnvio(async () => {
      const r = await enviarMensagemSimulada(telefone, t);
      if (r.error) setErro(r.error);
      else {
        setTexto("");
        setMensagens(await lerConversaSimulada(telefone));
      }
    });
  }

  return (
    <div className="flex flex-1 flex-col gap-4 p-4 sm:p-6">
      <div>
        <h1 className="text-2xl font-bold tracking-tight text-black sm:text-3xl dark:text-zinc-50">
          Simulador do WhatsApp
        </h1>
        <p className="text-zinc-600 dark:text-zinc-400">
          Converse como se fosse o produtor, sem celular. A resposta vem do atendimento do site, não do n8n.
        </p>
        <Link href="/gestor/agente" className="text-sm text-agente-ink underline">
          Voltar pro Agente
        </Link>
      </div>

      <p className="rounded-2xl bg-alerta-tint p-4 text-sm text-alerta-ink">
        O que for registrado aqui grava de verdade na fazenda escolhida e conta no limite diário do
        WhatsApp dela. Use a Fazenda Teste. Não use o número de um produtor que esteja conversando com o bot
        agora.
      </p>

      {numeros.length === 0 ? (
        <p className="text-zinc-600 dark:text-zinc-400">Nenhum número de WhatsApp ativo cadastrado.</p>
      ) : (
        <>
          <div className="flex flex-col gap-1">
            <label htmlFor="simulador_numero" className="text-base font-medium text-black dark:text-zinc-50">
              Falar como
            </label>
            <select
              id="simulador_numero"
              value={telefone}
              onChange={(e) => setTelefone(e.target.value)}
              className={CAMPO_CLASSES}
            >
              {numeros.map((n) => (
                <option key={n.telefone} value={n.telefone}>
                  {n.fazenda} · {n.telefone}
                </option>
              ))}
            </select>
          </div>

          <div className="flex min-h-64 flex-col gap-2 rounded-2xl border border-black/[.08] p-3 dark:border-white/[.145]">
            {mensagens.length === 0 && (
              <p className="text-sm text-zinc-500">Nenhuma mensagem nas últimas conversas deste número.</p>
            )}
            {mensagens.map((m) => (
              <div
                key={m.id}
                className={`max-w-[85%] whitespace-pre-wrap rounded-2xl px-3 py-2 text-sm ${
                  m.direcao === "entrada"
                    ? "self-end bg-emerald-100 text-black dark:bg-emerald-900/50 dark:text-zinc-50"
                    : "self-start bg-zinc-100 text-black dark:bg-white/[.08] dark:text-zinc-50"
                }`}
              >
                {m.texto || "(sem texto)"}
                <span className="mt-1 block text-right text-[11px] text-zinc-500">
                  {hora.format(new Date(m.quando)).replace(",", "")}
                </span>
              </div>
            ))}
            <div ref={fim} />
          </div>

          <form onSubmit={enviar} className="flex gap-2">
            <input
              value={texto}
              onChange={(e) => setTexto(e.target.value)}
              placeholder="Ex.: vaca 12 deu 10 litros de manhã"
              aria-label="Mensagem"
              className={`${CAMPO_CLASSES} flex-1`}
              maxLength={2000}
            />
            <button
              type="submit"
              disabled={enviando || !texto.trim()}
              className="rounded-md bg-agente px-4 py-2.5 font-medium text-white disabled:opacity-50"
            >
              {enviando ? "Enviando..." : "Enviar"}
            </button>
          </form>
          {erro && <p className="text-sm text-red-600">{erro}</p>}
        </>
      )}
    </div>
  );
}
