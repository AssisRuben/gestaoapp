import "server-only";
import { createClient } from "./supabase/server";
import { hojeBrasil } from "./datas";
import { rodarAgente, type Chamada } from "./bot-agente";
import { criarChamadaOpenAI } from "./bot-agente-openai";

// Perguntas do gestor ao banco (aba Agente → Perguntas, 0076). A IA escreve SELECTs e o banco roda
// cada um em gestor_consultar_banco: transação somente leitura, só o schema public, só gestor. A
// chamada usa a SESSÃO do gestor (não a service role): o banco confere quem pergunta e o tempo
// limite do papel authenticated corta consulta pesada.
//
// IA_MODELO_PERGUNTAS / IA_RACIOCINIO_PERGUNTAS trocam o modelo sem mexer no código. O raciocínio
// padrão é "low", não o "minimal" do WhatsApp: aqui a conta (SQL com junções) importa mais que a pressa.

const MAX_RESULTADO = 20_000; // letras do resultado de cada consulta que voltam pro modelo
const ESQUEMA_VALE_MS = 10 * 60_000;

const REGRAS = `Você responde perguntas do gestor do programa Gestão Pec (fazendas leiteiras do Ceará, metodologia Balde Cheio) consultando o banco de dados Postgres.

Como trabalhar:
- Use a ferramenta consultar_sql quantas vezes precisar. Ela roda UM select por vez (pode usar WITH), só lê, só enxerga o schema public e devolve até 200 linhas em JSON. Se der erro, leia a mensagem, corrija e tente de novo.
- Nunca invente número nem nome: tudo que afirmar tem que ter vindo de uma consulta. Se o banco não tem a informação, diga que não tem.
- Conte e agregue no SQL (count, sum, avg, group by) em vez de trazer linhas pra contar.
- Mostre fazendas pelo nome (propriedades.nome_propriedade), nunca pelo id. Vaca pelo número (vacas.numero_identificacao) e nome, se tiver.
- Responda em português, direto: primeiro a resposta, depois a lista ou os números que a sustentam. Diga em uma linha o critério usado quando não for óbvio (ex.: "considerei só fazendas que recebem doses do programa"). Datas em dd/mm/aaaa. Sem tabelas markdown; listas com hífen.
- Você só lê. Se pedirem pra mudar algo, diga onde fazer isso no site.

O banco (regras que não aparecem no esquema):
- Hoje: use _hoje_fazenda() (fuso de Fortaleza), não current_date.
- propriedades = fazendas. plano 'pagante' (padrão) ou 'acompanhamento' (acompanhada pelo técnico, sem WhatsApp). Fazenda "do programa de sêmen" = tem linha em entregas_doses.
- vacas.status_produtivo: novilha | lactacao | seca. status_reprodutivo: vazia | prenhe | vazia_em_servico.
- partos.ativa = true é a lactação atual (um por vaca). Lactações encerradas e o leite/coberturas delas são arquivados em partos_historico, controle_leite_historico, coberturas_historico — some as duas tabelas quando a pergunta for sobre histórico.
- controle_leite: uma linha por vaca/dia/ordenha (periodo manha|tarde|dia_inteiro). Litros por vaca por dia = soma das ordenhas do dia. A view leite_diario_propriedade já soma por fazenda/dia (inclui arquivado).
- coberturas.diagnostico_prenhez: pendente | positivo | negativo. A view coberturas_atuais tem a cobertura atual de cada vaca. Parto previsto = data_cobertura + 283; secagem = parto previsto − 60.
- financeiro: tipo receita | despesa, categoria livre em minúsculas sem acento. financeiro_diario_propriedade soma por fazenda/dia.
- Programa de sêmen: touros, entregas_doses (fazenda; recebido_em nulo = não confirmada), entregas_doses_tecnico, saldo_doses (por fazenda e touro), saldo_doses_tecnico, entidades (associações, prefeituras…), entregas_doses_entidade, saldo_doses_entidade, baixas_doses.
- Kits de inseminação: kits_inseminacao (patrimonio, entidade_id, propriedade_id OU tecnico_id, cedido_em, recebido_em). Botijão: botijao_abastecimentos (kit_id, propriedade_id, data, nivel_cm, valor); botijao_situacao = último abastecimento por fazenda.
- Funções prontas (chame no FROM): alertas_kits() (kit cedido há 60+ dias sem abastecer), alertas_reprodutivos() (tipo: diagnostico_atrasado, secagem_atrasada, parto_atrasado, vazia_muito_tempo, doses_nao_confirmadas, botijao_sem_abastecer), indicadores_todas_fazendas() (L/vaca/dia, produção, receita, despesa, custo/litro por fazenda), indicadores_entidades(), resumo_fazendas (view: rebanho, último lançamento, IEP).
- WhatsApp: usuarios_whatsapp (telefone da fazenda), bot_conversas e bot_mensagens (conversas com o agente; direcao entrada = produtor, saida = agente ou gestor com autor_id), interacoes_log (intenção de cada atendimento).
- Visitas técnicas: visitas e recomendacoes (concluida_em nulo = em aberto). Perfil da fazenda: perfil_fazenda_atual.
- Datas como date; created_at em timestamptz (UTC).`;

const FERRAMENTA_SQL = {
  nome: "consultar_sql",
  descricao:
    "Roda um SELECT (ou WITH ... SELECT) no banco, só leitura, e devolve as linhas em JSON (máx. 200). Um comando por vez, sem ponto e vírgula no meio.",
  parametros: {
    type: "object",
    properties: {
      sql: { type: "string", description: "A consulta SQL (Postgres)." },
      motivo: { type: "string", description: "Em poucas palavras, o que esta consulta procura." },
    },
    required: ["sql"],
  },
};

let esquemaGuardado: { texto: string; em: number } | null = null;

type Sessao = Awaited<ReturnType<typeof createClient>>;

async function esquema(db: Sessao): Promise<string> {
  if (esquemaGuardado && Date.now() - esquemaGuardado.em < ESQUEMA_VALE_MS) return esquemaGuardado.texto;
  const { data, error } = await db.rpc("gestor_esquema_banco");
  if (error) throw new Error(`gestor_esquema_banco: ${error.message}`);
  esquemaGuardado = { texto: String(data ?? ""), em: Date.now() };
  return esquemaGuardado.texto;
}

export type ConsultaFeita = { motivo: string | null; sql: string; linhas: number | null; erro: string | null };
export type TurnoPergunta = { pergunta: string; resposta: string };

export async function responderPergunta(
  pergunta: string,
  anteriores: TurnoPergunta[],
): Promise<{ texto: string; consultas: ConsultaFeita[] }> {
  if (!process.env.OPENAI_API_KEY) {
    return { texto: "Falta configurar a OPENAI_API_KEY no servidor.", consultas: [] };
  }
  const db = await createClient();
  const mapa = await esquema(db);

  const chamadas: Chamada[] = [];
  const consultas: ConsultaFeita[] = [];

  const r = await rodarAgente({
    contexto: `Hoje: ${hojeBrasil()}.\n\nTabelas e views do schema public (nome(coluna tipo, ...)):\n${mapa}`,
    historico: anteriores.slice(-4).flatMap((t) => [
      { direcao: "entrada" as const, texto: t.pergunta },
      { direcao: "saida" as const, texto: t.resposta },
    ]),
    mensagem: pergunta,
    chamarModelo: criarChamadaOpenAI({
      instrucoes: REGRAS,
      ferramentas: [FERRAMENTA_SQL],
      modelo: process.env.IA_MODELO_PERGUNTAS || process.env.IA_MODELO,
      esforco: process.env.IA_RACIOCINIO_PERGUNTAS || "low",
      maxTokens: 12_000,
    }),
    executar: async (nome, args) => {
      if (nome !== "consultar_sql") return `Ferramenta desconhecida: ${nome}`;
      const sql = String(args.sql ?? "");
      const motivo = typeof args.motivo === "string" ? args.motivo : null;
      const { data, error } = await db.rpc("gestor_consultar_banco", { p_sql: sql });
      if (error) {
        consultas.push({ motivo, sql, linhas: null, erro: error.message });
        return `Erro do banco: ${error.message}`;
      }
      const linhas = Array.isArray(data) ? data : [];
      consultas.push({ motivo, sql, linhas: linhas.length, erro: null });
      const json = JSON.stringify(linhas);
      return json.length > MAX_RESULTADO
        ? `${json.slice(0, MAX_RESULTADO)}… [resultado cortado: ${linhas.length} linhas; agregue no SQL ou filtre]`
        : json;
    },
    chamadas,
    maxVoltas: 10,
    formatar: (t) => t.replace(/^#+\s*/gm, "").replace(/\n{3,}/g, "\n\n").trim(),
  });

  const texto =
    r.texto ??
    (r.motivo === "voltas demais"
      ? "Não cheguei a uma resposta com as consultas que fiz. Tente perguntar de um jeito mais específico."
      : "Não consegui responder agora. Tente de novo.");
  return { texto, consultas };
}
