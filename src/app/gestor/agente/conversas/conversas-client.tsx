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
const soDia = new Intl.DateTimeFormat("pt-BR", { ...fuso, day: "2-digit", month: "2-digit" });
const diaIso = new Intl.DateTimeFormat("en-CA", { ...fuso, year: "numeric", month: "2-digit", day: "2-digit" });
const quando = (iso: string) => diaHora.format(new Date(iso)).replace(",", "");

type Filtro = "todas" | "sem_resposta" | "com_gestor" | "sem_conversa";

/** "(85) 99999-9999" a partir da chave do banco (55 + DDD + número, às vezes sem o nono dígito). */
function telefoneLegivel(chave: string) {
  const d = chave.replace(/^55/, "");
  if (d.length === 10) return `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`;
  if (d.length === 11) return `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}`;
  return chave;
}

/** Duas letras do nome da fazenda, sem "Fazenda", "Sítio"... */
function iniciais(nome: string | null) {
  const palavras = (nome ?? "?")
    .replace(/^(fazenda|faz\.|s[ií]tio|ch[aá]cara|assoc\.?|associa[çc][ãa]o|secretaria|secret[áa]ria)\s+(d[aeo]s?\s+)?/i, "")
    .split(/\s+/)
    // só palavras de letras com mais de 2 ("Sitio Moreira 01" → MO, não M0; "da", "de" ficam de fora)
    .filter((p) => p.length > 2 && /^\p{L}/u.test(p));
  const letras = palavras.length >= 2 ? palavras[0][0] + palavras[1][0] : (palavras[0] ?? nome ?? "?").slice(0, 2);
  return letras.toUpperCase();
}

const semConversa = (c: ConversaResumo) => c.tem_conversa === false;

export function ConversasClient({
  iniciais: conversasIniciais,
  erroInicial,
  hoje,
}: {
  iniciais: ConversaResumo[];
  erroInicial: string | null;
  /** AAAA-MM-DD em Fortaleza (do servidor): "hoje" e "ontem" na lista */
  hoje: string;
}) {
  const [conversas, setConversas] = useState(conversasIniciais);
  const [selecionada, setSelecionada] = useState<string | null>(null);
  const [mensagens, setMensagens] = useState<MensagemConversa[]>([]);
  const [busca, setBusca] = useState("");
  const [filtro, setFiltro] = useState<Filtro>("todas");
  const [texto, setTexto] = useState("");
  const [erro, setErro] = useState<string | null>(erroInicial);
  const [ocupado, startTransition] = useTransition();
  const caixa = useRef<HTMLDivElement>(null);
  // a caixa só desce sozinha se o gestor já estava no fim (não puxa quem está lendo mensagem antiga)
  const colado = useRef(true);

  const ontem = useMemo(() => {
    const d = new Date(`${hoje}T12:00:00Z`);
    d.setUTCDate(d.getUTCDate() - 1);
    return d.toISOString().slice(0, 10);
  }, [hoje]);

  /** "15:32" hoje, "ontem", senão "13/12" */
  const quandoCurto = (iso: string) => {
    const dia = diaIso.format(new Date(iso));
    if (dia === hoje) return soHora.format(new Date(iso));
    if (dia === ontem) return "ontem";
    return soDia.format(new Date(iso));
  };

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

  const atual = conversas.find((c) => c.telefone === selecionada) ?? null;
  const abertaTemConversa = !!atual && !semConversa(atual);

  // conversa aberta: relê a cada 3 s
  useEffect(() => {
    if (!selecionada || !abertaTemConversa) return;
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
  }, [selecionada, abertaTemConversa]);

  const ultimaId = mensagens.at(-1)?.id;
  useEffect(() => {
    // rola só a caixa das mensagens: scrollIntoView rolava a página inteira a cada mensagem nova
    const el = caixa.current;
    if (el && colado.current) el.scrollTop = el.scrollHeight;
  }, [ultimaId]);

  const contagem = useMemo(
    () => ({
      todas: conversas.length,
      sem_resposta: conversas.filter((c) => c.aguardando).length,
      com_gestor: conversas.filter((c) => !!c.humano_ate).length,
      sem_conversa: conversas.filter(semConversa).length,
    }),
    [conversas],
  );

  const filtradas = useMemo(() => {
    const t = busca.trim().toLowerCase();
    const digitos = t.replace(/\D/g, "");
    return conversas.filter((c) => {
      if (filtro === "sem_resposta" && !c.aguardando) return false;
      if (filtro === "com_gestor" && !c.humano_ate) return false;
      if (filtro === "sem_conversa" && !semConversa(c)) return false;
      if (!t) return true;
      return (
        (c.nome_propriedade ?? "").toLowerCase().includes(t) ||
        (c.municipio ?? "").toLowerCase().includes(t) ||
        (digitos.length >= 3 && c.telefone.includes(digitos))
      );
    });
  }, [conversas, busca, filtro]);

  /** a fazenda já conversa com o agente por outro número? (ex.: Fazenda Teste com 3 números) */
  const outroNumero = (c: ConversaResumo) =>
    conversas.find((x) => !semConversa(x) && x.propriedade_id && x.propriedade_id === c.propriedade_id) ?? null;

  /** linha do último uso de quem ainda não falou com o agente */
  const usoSemConversa = (c: ConversaResumo) => {
    const outro = outroNumero(c);
    if (outro) return `Outro número: a fazenda conversa pelo ${telefoneLegivel(outro.telefone)}`;
    if (c.ultimo_uso) return `Último uso do WhatsApp: ${soDia.format(new Date(c.ultimo_uso))} (bot antigo)`;
    return "Nunca usou o WhatsApp";
  };

  const conversando = filtradas.filter((c) => !semConversa(c));
  const caladas = filtradas.filter(semConversa);

  const comHumano = !!atual?.humano_ate; // o banco já devolve nulo quando a pausa acabou
  const assumidasEsperando = conversas.filter((c) => c.aguardando && c.humano_ate).length;

  async function recarregar() {
    const r = await listarConversas();
    if (!r.error) setConversas(r.conversas);
    if (selecionada && abertaTemConversa) setMensagens(await lerConversa(selecionada));
  }

  function abrir(telefone: string) {
    setSelecionada(telefone);
    setMensagens([]);
    colado.current = true;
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
    colado.current = true; // a própria resposta sempre aparece
    startTransition(async () => {
      const r = await responderConversa(selecionada, t);
      if (r.error) setErro(r.error);
      else setTexto("");
      await recarregar();
    });
  }

  function previa(c: ConversaResumo) {
    const tipo = c.ultimo_tipo === "audio" ? "(áudio) " : c.ultimo_tipo === "foto" ? "(foto) " : "";
    const quem =
      c.ultima_direcao === "saida" ? `${c.ultimo_autor ?? "Agente"}: ` : "";
    return `${quem}${tipo}${c.ultimo_texto ?? ""}`.trim() || "(sem texto)";
  }

  const FILTROS: { id: Filtro; rotulo: string }[] = [
    { id: "todas", rotulo: "Todas" },
    { id: "sem_resposta", rotulo: "Sem resposta" },
    { id: "com_gestor", rotulo: "Com gestor" },
    { id: "sem_conversa", rotulo: "Ainda não falaram" },
  ];

  function itemConversa(c: ConversaResumo) {
    const ativa = c.telefone === selecionada;
    return (
      <li key={c.telefone}>
        <button
          type="button"
          onClick={() => abrir(c.telefone)}
          aria-current={ativa ? "true" : undefined}
          className={`flex w-full gap-3 p-3 text-left ${
            ativa ? "bg-agente-tint" : "hover:bg-black/[.03] dark:hover:bg-white/[.05]"
          }`}
        >
          <span className="relative flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-agente text-sm font-semibold text-white">
            {iniciais(c.nome_propriedade)}
            {c.aguardando && (
              <span
                className="absolute -right-0.5 -top-0.5 h-3 w-3 rounded-full border-2 border-white bg-alerta dark:border-zinc-900"
                aria-label="sem resposta"
              />
            )}
          </span>
          <span className="flex min-w-0 flex-1 flex-col gap-0.5">
            <span className="flex items-baseline justify-between gap-2">
              <span className={`truncate text-black dark:text-zinc-50 ${c.aguardando ? "font-bold" : "font-medium"}`}>
                {c.nome_propriedade ?? "Fazenda sem nome"}
              </span>
              {c.ultima_em && (
                <span
                  className={`shrink-0 text-xs tabular-nums ${c.aguardando ? "font-semibold text-alerta-ink" : "text-zinc-500"}`}
                >
                  {quandoCurto(c.ultima_em)}
                </span>
              )}
            </span>
            <span className="truncate text-sm text-zinc-600 dark:text-zinc-400">{previa(c)}</span>
            <span className="flex flex-wrap items-center gap-1 text-xs text-zinc-500">
              {c.municipio && <span>{c.municipio}</span>}
              {c.municipio && !!c.mensagens_7d && <span aria-hidden="true">·</span>}
              {!!c.mensagens_7d && (
                <span>
                  {c.mensagens_7d} {c.mensagens_7d === 1 ? "mensagem" : "mensagens"} na semana
                </span>
              )}
              {c.humano_ate && (
                <span className="rounded-full bg-agente px-2 py-0.5 text-white">com {c.humano_nome ?? "gestor"}</span>
              )}
              {c.ensaio && (
                <span className="rounded-full bg-zinc-200 px-2 py-0.5 text-zinc-700 dark:bg-white/[.1] dark:text-zinc-300">
                  ensaio
                </span>
              )}
            </span>
          </span>
        </button>
      </li>
    );
  }

  function itemSemConversa(c: ConversaResumo) {
    const ativa = c.telefone === selecionada;
    return (
      <li key={c.telefone}>
        <button
          type="button"
          onClick={() => abrir(c.telefone)}
          aria-current={ativa ? "true" : undefined}
          className={`flex w-full gap-3 p-3 text-left ${
            ativa ? "bg-agente-tint" : "hover:bg-black/[.03] dark:hover:bg-white/[.05]"
          }`}
        >
          <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-zinc-200 text-sm font-semibold text-zinc-600 dark:bg-white/[.1] dark:text-zinc-300">
            {iniciais(c.nome_propriedade)}
          </span>
          <span className="flex min-w-0 flex-1 flex-col gap-0.5">
            <span className="truncate font-medium text-zinc-700 dark:text-zinc-300">
              {c.nome_propriedade ?? "Fazenda sem nome"}
            </span>
            <span className="truncate text-xs text-zinc-500">
              {[c.municipio, telefoneLegivel(c.telefone)].filter(Boolean).join(" · ")}
            </span>
            <span className="text-xs text-zinc-500">{usoSemConversa(c)}</span>
          </span>
        </button>
      </li>
    );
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

      {assumidasEsperando > 0 && (
        <p className="rounded-2xl bg-alerta-tint p-3 text-sm text-alerta-ink">
          {assumidasEsperando === 1
            ? "1 conversa assumida tem mensagem do produtor esperando resposta."
            : `${assumidasEsperando} conversas assumidas têm mensagem do produtor esperando resposta.`}
        </p>
      )}

      <div className="grid gap-4 md:grid-cols-[22rem_1fr]">
        {/* lista */}
        <div className={`flex min-w-0 flex-col gap-2 ${selecionada ? "hidden md:flex" : "flex"}`}>
          <input
            value={busca}
            onChange={(e) => setBusca(e.target.value)}
            placeholder="Buscar fazenda, município ou telefone"
            aria-label="Buscar conversa"
            className={CAMPO_CLASSES}
          />
          <div className="flex flex-wrap gap-1.5" role="group" aria-label="Filtrar conversas">
            {FILTROS.map((f) => {
              const ativo = filtro === f.id;
              const n = contagem[f.id];
              return (
                <button
                  key={f.id}
                  type="button"
                  onClick={() => setFiltro(f.id)}
                  aria-pressed={ativo}
                  className={`rounded-full px-3 py-1 text-sm ${
                    ativo
                      ? "bg-agente text-white"
                      : "bg-agente-tint text-agente-ink hover:bg-agente/20"
                  }`}
                >
                  {f.rotulo} <span className="tabular-nums opacity-80">{n}</span>
                </button>
              );
            })}
          </div>

          <div className="max-h-[calc(100vh-18rem)] min-h-64 overflow-y-auto rounded-2xl border border-black/[.08] dark:border-white/[.145]">
            {filtradas.length === 0 && <p className="p-4 text-sm text-zinc-500">Nenhuma fazenda nesse filtro.</p>}
            {conversando.length > 0 && (
              <ul className="divide-y divide-black/[.08] dark:divide-white/[.145]">{conversando.map(itemConversa)}</ul>
            )}
            {caladas.length > 0 && (
              <>
                <p className="sticky top-0 border-y border-black/[.08] bg-zinc-50 px-3 py-2 text-xs font-semibold uppercase tracking-wide text-zinc-500 dark:border-white/[.145] dark:bg-zinc-900">
                  Ainda não falaram com o agente ({caladas.length})
                </p>
                <ul className="divide-y divide-black/[.08] dark:divide-white/[.145]">{caladas.map(itemSemConversa)}</ul>
              </>
            )}
          </div>
        </div>

        {/* conversa */}
        <div className={`flex min-w-0 flex-col gap-3 ${selecionada ? "flex" : "hidden md:flex"}`}>
          {!atual ? (
            <p className="rounded-2xl border border-dashed border-black/[.15] p-6 text-center text-zinc-500 dark:border-white/[.2]">
              Escolha uma fazenda na lista.
            </p>
          ) : semConversa(atual) ? (
            <div className="flex flex-col gap-3">
              <button
                type="button"
                onClick={() => setSelecionada(null)}
                className="self-start text-sm text-agente-ink underline md:hidden"
              >
                ← Conversas
              </button>
              <div className="rounded-2xl border border-black/[.08] p-4 dark:border-white/[.145]">
                <p className="font-semibold text-black dark:text-zinc-50">{atual.nome_propriedade ?? "Fazenda sem nome"}</p>
                <p className="text-sm text-zinc-500">
                  {[atual.municipio, telefoneLegivel(atual.telefone)].filter(Boolean).join(" · ")}
                </p>
                <p className="mt-3 text-sm text-zinc-700 dark:text-zinc-300">
                  Esse número ainda não mandou mensagem pro agente.
                  {outroNumero(atual)
                    ? ` A fazenda conversa pelo ${telefoneLegivel(outroNumero(atual)!.telefone)}.`
                    : atual.ultimo_uso
                      ? ` A última vez que a fazenda usou o WhatsApp foi em ${soDia.format(new Date(atual.ultimo_uso))}, ainda no bot antigo.`
                      : " A fazenda nunca usou o WhatsApp."}
                </p>
                {outroNumero(atual) && (
                  <button
                    type="button"
                    onClick={() => abrir(outroNumero(atual)!.telefone)}
                    className="mt-2 text-sm text-agente-ink underline"
                  >
                    Abrir a conversa da fazenda
                  </button>
                )}
                <p className="mt-2 text-sm text-zinc-500">
                  Pelo painel só dá pra responder quem escreveu primeiro: mandar mensagem pra quem não escreveu
                  arrisca o bloqueio do número do bot.
                </p>
              </div>
            </div>
          ) : (
            <>
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="min-w-0">
                  <button
                    type="button"
                    onClick={() => setSelecionada(null)}
                    className="mb-1 text-sm text-agente-ink underline md:hidden"
                  >
                    ← Conversas
                  </button>
                  <p className="font-semibold text-black dark:text-zinc-50">{atual.nome_propriedade ?? "Fazenda sem nome"}</p>
                  <p className="text-sm text-zinc-500">
                    {[atual.municipio, telefoneLegivel(atual.telefone)].filter(Boolean).join(" · ")}
                  </p>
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

              <div
                ref={caixa}
                onScroll={(e) => {
                  const el = e.currentTarget;
                  colado.current = el.scrollHeight - el.scrollTop - el.clientHeight < 40;
                }}
                className="flex max-h-[calc(100vh-22rem)] min-h-64 flex-col gap-2 overflow-y-auto rounded-2xl border border-black/[.08] p-3 dark:border-white/[.145]"
              >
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
