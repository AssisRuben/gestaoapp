import "server-only";
import { createServiceClient } from "./supabase/service";
import { hojeBrasil } from "./datas";
import { REGRAS_AGENTE, contextoDaConversa } from "./bot-regras";
import { FERRAMENTAS, interpretarVaca, intencaoDasChamadas } from "./bot-ferramentas";
import { rodarAgente, resumoDasChamadas, type Chamada, type ChamarModelo, type Item } from "./bot-agente";
import type { Atendente } from "./bot-atendimento";

// O agente de verdade (fase 3): OpenAI (Responses API, por fetch) + as ferramentas ligadas às
// funções bot_* do banco. O telefone vem da conversa, nunca do modelo — uma ferramenta não
// consegue mexer em outra fazenda. IA_MODELO troca o modelo (padrão: o mesmo do n8n).

type Db = ReturnType<typeof createServiceClient>;
type Args = Record<string, unknown>;

// gpt-5-mini foi aposentado pela OpenAI (erro 404 desde 12/12/2026: o agente respondeu "tive um
// problema" pra todo mundo até trocarem IA_MODELO no Coolify). IA_MODELO continua mandando.
const MODELO_PADRAO = "gpt-5.4-mini";
const ESFORCO_PADRAO = "low";
const CONSULTAS = new Set(["consultar_vaca", "listar_vacas", "relatorio", "consultar_financeiro", "buscar_vaca"]);
// consultas cujo texto já vem pronto do banco: deu certo e foi a única ação → vai direto pro produtor
const PRONTAS = new Set(["consultar_vaca", "relatorio", "consultar_financeiro"]);
const FOTO_VALE_MIN = 15;

// ============================================================
// Modelo
// ============================================================

export type FerramentaModelo = { nome: string; descricao: string; parametros: Record<string, unknown> };

/**
 * Chamada à Responses API da OpenAI com as instruções e ferramentas dadas. O bot usa as regras do
 * WhatsApp; as perguntas do gestor (gestor-perguntas.ts) usam outras, com a mesma chave.
 */
export function criarChamadaOpenAI(p: {
  instrucoes: string;
  ferramentas: FerramentaModelo[];
  modelo?: string;
  esforco?: string;
  maxTokens?: number;
}): ChamarModelo {
  return async (input: Item[]) => {
    const chave = process.env.OPENAI_API_KEY;
    if (!chave) throw new Error("OPENAI_API_KEY não está configurada");
    const modelo = p.modelo || MODELO_PADRAO;
    const raciocinio = /^(gpt-5|o\d)/.test(modelo);
    const r = await fetch("https://api.openai.com/v1/responses", {
      method: "POST",
      headers: { Authorization: `Bearer ${chave}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: modelo,
        instructions: p.instrucoes,
        input,
        tools: p.ferramentas.map((f) => ({
          type: "function",
          name: f.nome,
          description: f.descricao,
          parameters: f.parametros,
          strict: false,
        })),
        store: false,
        max_output_tokens: p.maxTokens ?? 6000,
        // store:false — o raciocínio volta criptografado pra seguir nas próximas voltas
        ...(raciocinio
          ? { reasoning: { effort: p.esforco || ESFORCO_PADRAO }, include: ["reasoning.encrypted_content"] }
          : {}),
      }),
      signal: AbortSignal.timeout(90_000),
    });
    if (!r.ok) throw new Error(`OpenAI ${r.status}: ${(await r.text()).slice(0, 300)}`);
    const j = (await r.json()) as { output?: Item[] };
    return { output: Array.isArray(j.output) ? j.output : [] };
  };
}

// O gpt-5.4-mini não aceita "minimal" (só none, low, medium, high, xhigh). "low" funciona nos dois;
// IA_RACIOCINIO=none deixa o WhatsApp mais rápido no 5.4 sem mexer no código.
const chamarOpenAI: ChamarModelo = (input) =>
  criarChamadaOpenAI({
    instrucoes: REGRAS_AGENTE,
    ferramentas: FERRAMENTAS,
    modelo: process.env.IA_MODELO,
    esforco: process.env.IA_RACIOCINIO || ESFORCO_PADRAO,
  })(input);

// ============================================================
// Ferramentas
// ============================================================

const nulo = (v: unknown) => (v === undefined || v === "" ? null : v);
const txt = (v: unknown) => (v === undefined || v === null || v === "" ? null : String(v));
const num = (v: unknown) => {
  if (v === undefined || v === null || v === "") return null;
  const n = typeof v === "number" ? v : Number(String(v).replace(",", "."));
  return Number.isFinite(n) ? n : null;
};
const falha = (mensagem: string) => JSON.stringify({ ok: false, mensagem });

async function chamarRpc(db: Db, funcao: string, params: Args): Promise<string> {
  const { data, error } = await db.rpc(funcao, params);
  if (error) return falha(`Erro no sistema ao executar (${error.message}). Diga ao produtor que não foi registrado.`);
  return JSON.stringify(data);
}

/** Número da vaca pelo que o produtor falou; nome que não bate exato volta como erro com os parecidos. */
async function numeroDaVaca(db: Db, telefone: string, valor: unknown, papel = "vaca"): Promise<number | string> {
  const v = interpretarVaca(valor);
  if (!v) return falha(`Faltou dizer qual ${papel}.`);
  if ("numero" in v) return v.numero;
  const { data, error } = await db.rpc("bot_buscar_vaca", { p_telefone: telefone, p_texto: v.nome });
  if (error || !data?.ok) return falha(data?.mensagem ?? "Não consegui procurar a vaca agora.");
  const exatas = data.exatas as { numero: number; nome: string }[];
  const parecidas = data.parecidas as { numero: number; nome: string }[];
  if (exatas.length === 1) return exatas[0].numero;
  if (exatas.length > 1) {
    return falha(`Tem mais de uma vaca chamada "${v.nome}" (números ${exatas.map((e) => e.numero).join(", ")}). Pergunte qual.`);
  }
  if (parecidas.length) {
    const lista = parecidas.map((p) => `${p.nome} (vaca ${p.numero})`).join(", ");
    return falha(
      `Não achei ${papel} chamada "${v.nome}". Nomes parecidos: ${lista}. Pergunte ao produtor se é uma delas; não registre nada antes de ele confirmar.`,
    );
  }
  return falha(`Não achei ${papel} chamada "${v.nome}" no rebanho. Peça o número do brinco.`);
}

async function fotoDoBotijao(db: Db, telefone: string) {
  const desde = new Date(Date.now() - FOTO_VALE_MIN * 60_000).toISOString();
  const { data } = await db
    .from("bot_mensagens")
    .select("id, midia_path")
    .eq("telefone", telefone)
    .eq("direcao", "entrada")
    .eq("tipo", "foto")
    .eq("foto_usada", false)
    .not("midia_path", "is", null)
    .gte("created_at", desde)
    .order("id", { ascending: false })
    .limit(1);
  return data?.[0] ?? null;
}

// audio: a pergunta veio por áudio — as consultas pedem ao banco a versão curta, feita pra ser falada
async function executarFerramenta(db: Db, telefone: string, nome: string, a: Args, audio: boolean): Promise<string> {
  const tel = { p_telefone: telefone };
  // ferramentas que precisam do número da vaca
  const comVaca = async (fazer: (numero: number) => Promise<string>, campo = "vaca") => {
    const n = await numeroDaVaca(db, telefone, a[campo]);
    return typeof n === "number" ? fazer(n) : n;
  };

  switch (nome) {
    case "consultar_vaca":
      return comVaca((n) =>
        chamarRpc(db, "bot_consultar", {
          ...tel,
          p_intencao: "consultar_vaca",
          p_entidades: {
            numero_vaca: String(n),
            tipo_relatorio: a.assunto === "reproducao" ? "reprodutivo" : a.assunto === "leite" ? "leite" : "geral",
          },
          p_mensagem: "",
          p_audio: audio,
        }),
      );

    case "listar_vacas": {
      const r = await chamarRpc(db, "bot_listar_vacas", { ...tel, p_filtro: txt(a.filtro) ?? "todas" });
      // rótulo pronto ("vaca 14" / "vaca 102 · Mimosa"): o modelo copia em vez de montar (escrevia "vaca 14 · (…)")
      const j = JSON.parse(r) as { vacas?: { numero: number; nome?: string; rotulo?: string }[] };
      for (const v of j.vacas ?? []) v.rotulo = v.nome ? `vaca ${v.numero} · ${v.nome}` : `vaca ${v.numero}`;
      return JSON.stringify(j);
    }

    case "relatorio": {
      const tipos: Record<string, string> = {
        producao: "leite",
        reproducao: "reprodutivo",
        producao_e_reproducao: "geral",
        rebanho: "cadastro",
        doses: "doses",
      };
      return chamarRpc(db, "bot_consultar", {
        ...tel,
        p_intencao: "consultar_relatorio",
        p_entidades: {
          tipo_relatorio: tipos[String(a.tipo)] ?? "geral",
          periodo_dias: a.periodo === "ultimos_dias" ? num(a.dias) : null,
        },
        p_mensagem: a.periodo === "hoje" ? "hoje" : "",
        p_audio: audio,
      });
    }

    case "consultar_financeiro":
      return chamarRpc(db, "bot_consultar", {
        ...tel,
        p_intencao: "consultar_financeiro",
        p_entidades: {
          tipo_financeiro: txt(a.tipo),
          periodo_dias: a.periodo === "ultimos_dias" ? num(a.dias) : null,
        },
        p_mensagem: a.periodo === "hoje" ? "hoje" : a.periodo === "mes_atual" ? "mês" : "",
        p_audio: audio,
      });

    case "buscar_vaca":
      return chamarRpc(db, "bot_buscar_vaca", { ...tel, p_texto: txt(a.texto) ?? "" });

    case "registrar_leite": {
      const itens = Array.isArray(a.lancamentos) ? (a.lancamentos as Args[]) : [];
      if (!itens.length) return falha("Faltou dizer de qual vaca e quantos litros.");
      if (itens.length === 1) {
        // a vaca está no item, não no nível de cima dos argumentos
        const item = itens[0];
        const n = await numeroDaVaca(db, telefone, item.vaca);
        if (typeof n !== "number") return n;
        return chamarRpc(db, "bot_registrar_leite", {
          ...tel,
          p_numero_vaca: n,
          p_litros: num(item.litros),
          p_data: nulo(a.data),
          p_periodo: nulo(item.periodo ?? a.periodo),
        });
      }
      return chamarRpc(db, "bot_registrar_leites", {
        ...tel,
        p_itens: itens.map((i) => {
          const v = interpretarVaca(i.vaca);
          return {
            numero_vaca: v && "numero" in v ? String(v.numero) : null,
            nome_vaca: v && "nome" in v ? v.nome : null,
            litros: i.litros,
            periodo: nulo(i.periodo),
          };
        }),
        p_data: nulo(a.data),
        p_periodo: nulo(a.periodo),
      });
    }

    case "corrigir_leite":
      return comVaca((n) =>
        chamarRpc(db, "bot_corrigir_leite", {
          ...tel,
          p_numero_vaca: n,
          p_data: nulo(a.data),
          p_periodo: nulo(a.periodo),
          p_litros: num(a.litros),
        }),
      );

    case "registrar_parto":
      if (!txt(a.data)) return falha("Falta a data do parto. Pergunte quando foi.");
      return comVaca((n) =>
        chamarRpc(db, "bot_registrar_parto", {
          ...tel,
          p_numero_vaca: n,
          p_data_parto: a.data,
          p_numero_bezerro: num(a.numero_cria),
          p_sexo_bezerro: nulo(a.sexo_cria),
        }),
      );

    case "registrar_cobertura":
      return comVaca((n) =>
        chamarRpc(db, "bot_registrar_cobertura", {
          ...tel,
          p_numero_vaca: n,
          p_data_cobertura: nulo(a.data) ?? hojeBrasil(),
          p_touro_texto: txt(a.touro),
          p_anterior_nao_segurou: a.anterior_nao_segurou === true,
        }),
      );

    case "diagnosticar_prenhez":
      return comVaca((n) => chamarRpc(db, "bot_diagnosticar_prenhez", { ...tel, p_numero_vaca: n, p_resultado: txt(a.resultado) }));

    case "cadastrar_vaca": {
      let mae: number | null = null;
      if (txt(a.mae) && a.origem !== "comprada") {
        const m = await numeroDaVaca(db, telefone, a.mae, "mãe");
        if (typeof m !== "number") return m;
        mae = m;
      }
      return chamarRpc(db, "bot_cadastrar_vaca", {
        ...tel,
        p_numero_vaca: num(a.numero),
        p_numero_mae: mae,
        p_origem: nulo(a.origem),
        p_status_produtivo: nulo(a.situacao),
        p_status_reprodutivo: nulo(a.reproducao),
        p_nome: txt(a.nome),
      });
    }

    case "atualizar_vaca":
      return comVaca((n) =>
        chamarRpc(db, "bot_atualizar_vaca", {
          ...tel,
          p_numero_vaca: n,
          p_status_produtivo: nulo(a.situacao),
          p_status_reprodutivo: nulo(a.reproducao),
        }),
      );

    case "promover_bezerra":
      return chamarRpc(db, "bot_acao", { ...tel, p_acao: "promover_bezerro", p_entidades: { numero_bezerro: txt(a.numero_bezerra) } });

    case "registrar_financeiro":
      return chamarRpc(db, "bot_registrar_financeiro", {
        ...tel,
        p_tipo: txt(a.tipo),
        p_valor: num(a.valor),
        p_categoria: txt(a.categoria),
        p_data: nulo(a.data),
      });

    case "corrigir_financeiro":
      return chamarRpc(db, "bot_corrigir_financeiro", {
        ...tel,
        p_tipo: nulo(a.tipo),
        p_categoria: nulo(a.categoria),
        p_data: nulo(a.data),
        p_valor: num(a.valor_novo),
      });

    case "pedir_exclusao": {
      if (a.o_que === "financeiro") {
        return chamarRpc(db, "bot_preparar_exclusao", {
          ...tel,
          p_tipo: "financeiro",
          p_dados: { tipo: nulo(a.tipo), categoria: nulo(a.categoria), data: nulo(a.data) },
        });
      }
      return comVaca((n) =>
        chamarRpc(db, "bot_preparar_exclusao", {
          ...tel,
          p_tipo: "leite",
          p_dados: { numero_vaca: n, data: nulo(a.data), periodo: nulo(a.periodo) },
        }),
      );
    }

    case "confirmar_doses":
      return chamarRpc(db, "bot_acao", { ...tel, p_acao: "confirmar_doses", p_entidades: { touro_semen: txt(a.touro) } });

    case "registrar_botijao": {
      const foto = await fotoDoBotijao(db, telefone);
      if (!foto) {
        return falha(
          `Falta a foto da régua do botijão (mandada nos últimos ${FOTO_VALE_MIN} minutos). Peça a foto, com o nível e o valor na legenda.`,
        );
      }
      const r = await chamarRpc(db, "bot_registrar_botijao", {
        ...tel,
        p_entidades: { nivel_cm: num(a.nivel_cm), valor: num(a.valor), data: nulo(a.data), foto_path: foto.midia_path },
      });
      if ((JSON.parse(r) as { ok?: boolean }).ok) {
        await db.from("bot_mensagens").update({ foto_usada: true }).eq("id", foto.id);
      }
      return r;
    }

    default:
      return falha(`Ferramenta desconhecida: ${nome}`);
  }
}

/** Texto da consulta pronta que deu certo; o resto (erro, lista em JSON, registro) volta pro modelo. */
function textoPronto(nome: string, resultado: string): string | null {
  if (!PRONTAS.has(nome)) return null;
  try {
    const r = JSON.parse(resultado) as { ok?: boolean; mensagem?: unknown };
    return r.ok !== false && typeof r.mensagem === "string" && r.mensagem.trim() ? r.mensagem : null;
  } catch {
    return null;
  }
}

// ============================================================
// Atendente
// ============================================================

export const atendenteAgente: Atendente = async ({ telefone, propriedadeId, lote, historico }) => {
  const db = createServiceClient();
  const { data: fazenda } = propriedadeId
    ? await db.from("propriedades").select("nome_propriedade, nome_produtor").eq("id", propriedadeId).maybeSingle()
    : { data: null };

  const chamadas: Chamada[] = [];
  const registrou = () => chamadas.some((c) => !CONSULTAS.has(c.nome));
  const entidades = () => chamadas.map((c) => ({ ferramenta: c.nome, argumentos: c.args }));

  let texto: string | null;
  try {
    const r = await rodarAgente({
      contexto: contextoDaConversa({
        hoje: hojeBrasil(),
        fazenda: fazenda?.nome_propriedade ?? null,
        produtor: fazenda?.nome_produtor ?? null,
        respostaFalada: lote.responderEmAudio,
        fotoDisponivel: lote.fotoDisponivel,
      }),
      historico: historico.slice(-20),
      mensagem: lote.texto,
      chamarModelo: chamarOpenAI,
      executar: (nome, args) => executarFerramenta(db, telefone, nome, args, lote.responderEmAudio),
      chamadas,
      passarDireto: textoPronto,
    });
    texto = r.texto;
    if (!texto) console.error("[bot] agente sem resposta:", r.motivo);
  } catch (e) {
    // a IA caiu depois de gravar algo: NÃO deixa a fila tentar de novo (gravaria em dobro);
    // responde com o que as ferramentas devolveram
    if (!registrou()) throw e;
    console.error("[bot] agente caiu depois de registrar", e);
    texto = null;
  }

  texto ??= resumoDasChamadas(chamadas, CONSULTAS);
  if (!texto) {
    if (registrou()) texto = "Registrei o que você mandou, mas não consegui montar a resposta. Confira no site do Gestão Pec.";
    else throw new Error("o agente não respondeu");
  }
  return { texto, intencao: intencaoDasChamadas(chamadas), entidades: entidades() };
};
