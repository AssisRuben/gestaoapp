"use client";

import { useEffect, useMemo, useRef, useState, useTransition } from "react";
import {
  assumirConversa,
  lerConversa,
  listarConversas,
  responderConversa,
  type ConversaResumo,
  type MensagemConversa,
} from "./actions";

const CAMPO_CLASSES =
  "rounded-md border border-black/[.08] bg-zinc-100 px-4 py-2.5 text-base text-black outline-none focus:border-black/40 dark:border-white/[.145] dark:bg-white/[.08] dark:text-zinc-50 dark:focus:border-white/40";

const fuso = { timeZone: "America/Fortaleza" } as const;
const diaHora = new Intl.DateTimeFormat("pt-BR", { ...fuso, day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
const soHora = new Intl.DateTimeFormat("pt-BR", { ...fuso, hour: "2-digit", minute: "2-digit" });
const quando = (iso: string) => diaHora.format(new Date(iso)).replace(",", "");

/** "(85) 99999-9999" a partir da chave do banco (55 + DDD + número, às vezes sem o nono dígito). */
function telefoneLegivel(chave: string) {
  const d = chave.replace(/^55/, "");
  if (d.length === 10) return `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`;
  if (d.length === 11) return `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}`;
  return chave;
}

function previa(c: ConversaResumo) {
  const quem = c.ultima_direcao === "saida" ? "↩ " : "";
  const tipo = c.ultimo_tipo === "audio" ? "[áudio] " : c.ultimo_tipo === "foto" ? "[foto] " : "";
  return `${quem}${tipo}${c.ultimo_texto ?? ""}`.trim() || "(sem texto)";
}

export function ConversasClient({
  iniciais,
  erroInicial,
}: {
  iniciais: ConversaResumo[];
  erroInicial: string | null;
}) {
  const [conversas, setConversas] = useState(iniciais);
  const [selecionada, setSelecionada] = useState<string | null>(null);
  const [mensagens, setMensagens] = useState<MensagemConversa[]>([]);
  const [busca, setBusca] = useState("");
  const [texto, setTexto] = useState("");
  const [erro, setErro] = useState<string | null>(erroInicial);
  const [ocupado, startTransition] = useTransition();
  const fim = useRef<HTMLDivElement>(null);

  // lista: relê a cada 5 s
  useEffect(() => {
    let vivo = true;
    const id = setInterval(async () => {
      const r = await listarConversas();
      if (vivo && !r.error) setConversas(r.conversas);
    }, 5000);
    return () => {
      vivo = false;
      clearInterval(id);
    };
  }, []);

  // conversa aberta: relê a cada 3 s
  useEffect(() => {
    if (!selecionada) return;
    let vivo = true;
    const ler = async () => {
      const lidas = await lerConversa(selecionada);
      if (vivo) setMensagens(lidas);
    };
    const primeira = setTimeout(ler, 0);
    const id = setInterval(ler, 3000);
    return () => {
      vivo = false;
      clearTimeout(primeira);
      clearInterval(id);
    };
  }, [selecionada]);

  const ultimaId = mensagens.at(-1)?.id;
  useEffect(() => {
    fim.current?.scrollIntoView({ block: "end" });
  }, [ultimaId]);

  const filtradas = useMemo(() => {
    const t = busca.trim().toLowerCase();
    if (!t) return conversas;
    const digitos = t.replace(/\D/g, "");
    return conversas.filter(
      (c) =>
        (c.nome_propriedade ?? "").toLowerCase().includes(t) ||
        (digitos.length >= 3 && c.telefone.includes(digitos)),
    );
  }, [conversas, busca]);

  const atual = conversas.find((c) => c.telefone === selecionada) ?? null;
  // o banco já devolve humano_ate nulo quando a pausa acabou
  const comHumano = !!atual?.humano_ate;
  const aguardando = conversas.filter((c) => c.aguardando && c.humano_ate).length;

  async function recarregar() {
    const r = await listarConversas();
    if (!r.error) setConversas(r.conversas);
    if (selecionada) setMensagens(await lerConversa(selecionada));
  }

  function abrir(telefone: string) {
    setSelecionada(telefone);
    setMensagens([]);
    setTexto("");
    setErro(null);
  }

  function mudarPausa(assumir: boolean) {
    if (!selecionada) return;
    setErro(null);
    startTransition(async () => {
      const r = await assumirConversa(selecionada, assumir);
      if (r.error) setErro(r.error);
      await recarregar();
    });
  }

  function enviar(e: React.FormEvent) {
    e.preventDefault();
    if (!selecionada) return;
    setErro(null);
    const t = texto;
    startTransition(async () => {
      const r = await responderConversa(selecionada, t);
      if (r.error) setErro(r.error);
      else setTexto("");
      await recarregar();
    });
  }

  return (
    <div className="flex flex-1 flex-col gap-4 p-4 sm:p-6">
      <div>
        <h1 className="text-2xl font-bold tracking-tight text-black sm:text-3xl dark:text-zinc-50">
          Conversas do WhatsApp
        </h1>
        <p className="text-zinc-600 dark:text-zinc-400">
          O que os produtores falam com o agente. Assuma uma conversa pra responder você mesmo: o agente
          fica calado nela por 2 horas depois da sua última mensagem, ou até você devolver.
        </p>
      </div>

      {aguardando > 0 && (
        <p className="rounded-2xl bg-alerta-tint p-3 text-sm text-alerta-ink">
          {aguardando === 1
            ? "1 conversa assumida tem mensagem do produtor esperando resposta."
            : `${aguardando} conversas assumidas têm mensagem do produtor esperando resposta.`}
        </p>
      )}

      <div className="grid min-h-[32rem] gap-4 md:grid-cols-[20rem_1fr]">
        {/* lista */}
        <div className={`flex flex-col gap-2 ${selecionada ? "hidden md:flex" : "flex"}`}>
          <input
            value={busca}
            onChange={(e) => setBusca(e.target.value)}
            placeholder="Buscar fazenda ou telefone"
            aria-label="Buscar conversa"
            className={CAMPO_CLASSES}
          />
          <ul className="flex max-h-[70vh] flex-col divide-y divide-black/[.08] overflow-y-auto rounded-2xl border border-black/[.08] dark:divide-white/[.145] dark:border-white/[.145]">
            {filtradas.length === 0 && (
              <li className="p-4 text-sm text-zinc-500">Nenhuma conversa.</li>
            )}
            {filtradas.map((c) => {
              const pausada = !!c.humano_ate;
              return (
                <li key={c.telefone}>
                  <button
                    type="button"
                    onClick={() => abrir(c.telefone)}
                    className={`flex w-full flex-col gap-0.5 p-3 text-left ${
                      c.telefone === selecionada ? "bg-agente-tint" : "hover:bg-black/[.03] dark:hover:bg-white/[.05]"
                    }`}
                  >
                    <span className="flex items-center justify-between gap-2">
                      <span className="truncate font-medium text-black dark:text-zinc-50">
                        {c.nome_propriedade ?? "Fazenda sem nome"}
                      </span>
                      <span className="shrink-0 font-mono text-xs tabular-nums text-zinc-500">{quando(c.ultima_em)}</span>
                    </span>
                    <span className="truncate text-sm text-zinc-600 dark:text-zinc-400">{previa(c)}</span>
                    <span className="flex flex-wrap gap-1 text-xs">
                      {pausada && (
                        <span className="rounded-full bg-agente px-2 py-0.5 text-white">com {c.humano_nome ?? "gestor"}</span>
                      )}
                      {c.aguardando && (
                        <span className="rounded-full bg-alerta-tint px-2 py-0.5 text-alerta-ink">sem resposta</span>
                      )}
                      {c.ensaio && (
                        <span className="rounded-full bg-zinc-200 px-2 py-0.5 text-zinc-700 dark:bg-white/[.1] dark:text-zinc-300">
                          ensaio
                        </span>
                      )}
                    </span>
                  </button>
                </li>
              );
            })}
          </ul>
        </div>

        {/* conversa */}
        <div className={`flex flex-col gap-3 ${selecionada ? "flex" : "hidden md:flex"}`}>
          {!atual ? (
            <p className="rounded-2xl border border-dashed border-black/[.15] p-6 text-center text-zinc-500 dark:border-white/[.2]">
              Escolha uma conversa.
            </p>
          ) : (
            <>
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div>
                  <button
                    type="button"
                    onClick={() => setSelecionada(null)}
                    className="mb-1 text-sm text-agente-ink underline md:hidden"
                  >
                    ← Conversas
                  </button>
                  <p className="font-semibold text-black dark:text-zinc-50">{atual.nome_propriedade ?? "Fazenda sem nome"}</p>
                  <p className="font-mono text-sm text-zinc-500">{telefoneLegivel(atual.telefone)}</p>
                </div>
                {comHumano ? (
                  <button
                    type="button"
                    disabled={ocupado}
                    onClick={() => mudarPausa(false)}
                    className="rounded-md border border-agente px-4 py-2 font-medium text-agente-ink disabled:opacity-50"
                  >
                    Devolver ao agente
                  </button>
                ) : (
                  <button
                    type="button"
                    disabled={ocupado}
                    onClick={() => mudarPausa(true)}
                    className="rounded-md bg-agente px-4 py-2 font-medium text-white disabled:opacity-50"
                  >
                    Assumir conversa
                  </button>
                )}
              </div>

              {comHumano && (
                <p className="rounded-2xl bg-agente-tint p-3 text-sm text-agente-ink">
                  Com {atual.humano_nome ?? "o gestor"} até {soHora.format(new Date(atual.humano_ate!))}: o agente
                  não responde. Depois disso, ou se você devolver, ele responde o que tiver ficado sem resposta.
                </p>
              )}
              {atual.ensaio && (
                <p className="rounded-2xl bg-zinc-100 p-3 text-sm text-zinc-600 dark:bg-white/[.08] dark:text-zinc-400">
                  Conversa de ensaio (script de teste): o que você escrever aqui não sai pelo WhatsApp.
                </p>
              )}

              <div className="flex max-h-[60vh] min-h-64 flex-col gap-2 overflow-y-auto rounded-2xl border border-black/[.08] p-3 dark:border-white/[.145]">
                {mensagens.length === 0 && <p className="text-sm text-zinc-500">Carregando...</p>}
                {mensagens.map((m) => {
                  const humano = m.direcao === "saida" && !!m.autor_nome;
                  return (
                    <div
                      key={m.id}
                      className={`max-w-[85%] whitespace-pre-wrap rounded-2xl px-3 py-2 text-sm ${
                        m.direcao === "entrada"
                          ? "self-start bg-zinc-100 text-black dark:bg-white/[.08] dark:text-zinc-50"
                          : humano
                            ? "self-end bg-agente-tint text-black dark:text-zinc-50"
                            : "self-end bg-emerald-100 text-black dark:bg-emerald-900/50 dark:text-zinc-50"
                      }`}
                    >
                      <span className="mb-0.5 block text-[11px] font-medium text-zinc-500">
                        {m.direcao === "entrada" ? "Produtor" : humano ? m.autor_nome : "Agente"}
                        {m.tipo === "audio" ? " · áudio" : m.tipo === "foto" ? " · foto" : ""}
                      </span>
                      {m.texto || (m.tipo === "foto" ? "(foto sem legenda)" : "(sem texto)")}
                      <span className="mt-1 block text-right text-[11px] text-zinc-500">{quando(m.created_at)}</span>
                    </div>
                  );
                })}
                <div ref={fim} />
              </div>

              <form onSubmit={enviar} className="flex flex-col gap-2 sm:flex-row">
                <textarea
                  value={texto}
                  onChange={(e) => setTexto(e.target.value)}
                  onKeyDown={(e) => {
                    if (e.key === "Enter" && !e.shiftKey) {
                      e.preventDefault();
                      e.currentTarget.form?.requestSubmit();
                    }
                  }}
                  rows={2}
                  maxLength={3000}
                  placeholder={comHumano ? "Escreva pro produtor" : "Escreva pro produtor (enviar assume a conversa)"}
                  aria-label="Mensagem pro produtor"
                  className={`${CAMPO_CLASSES} flex-1 resize-y`}
                />
                <button
                  type="submit"
                  disabled={ocupado || !texto.trim()}
                  className="rounded-md bg-agente px-4 py-2.5 font-medium text-white disabled:opacity-50"
                >
                  {ocupado ? "Enviando..." : "Enviar"}
                </button>
              </form>
            </>
          )}
        </div>
      </div>
      {erro && <p className="text-sm text-red-600">{erro}</p>}
    </div>
  );
}
