// Ferramentas do agente do WhatsApp (fase 3 de deploy/PLANO_AGENTE_SITE.md): o que a IA vê
// (nome, descrição e parâmetros em JSON Schema) e a intenção que cada uma grava em interacoes_log
// (os mesmos nomes do classificador do n8n, pra aba Agente continuar comparável).
// Nenhuma ferramenta recebe telefone nem fazenda: isso vem da conversa (bot-agente-openai.ts).
// A execução fica em bot-agente-openai.ts; as regras, nas funções bot_* do banco.

type Esquema = Record<string, unknown>;
export type Ferramenta = { nome: string; descricao: string; parametros: Esquema; intencao: string };

const texto = (description: string): Esquema => ({ type: "string", description });
const numero = (description: string): Esquema => ({ type: "number", description });
const data = (description = "Data no formato AAAA-MM-DD."): Esquema => ({ type: "string", description });
const opcoes = (valores: string[], description: string): Esquema => ({ type: "string", enum: valores, description });
const objeto = (properties: Record<string, Esquema>, required: string[] = []): Esquema => ({
  type: "object",
  properties,
  required,
  additionalProperties: false,
});

const VACA = texto('A vaca como o produtor falou: número ("12") ou nome ("Mimosa").');
const ORDENHA = opcoes(["manha", "tarde", "dia_inteiro"], "Ordenha, só se o produtor disser.");

export const FERRAMENTAS: Ferramenta[] = [
  // ---------- consultas ----------
  {
    nome: "consultar_vaca",
    intencao: "consultar_vaca",
    descricao:
      "Ficha de uma vaca: situação, parto atual, dias em lactação e em aberto, última cobertura com o touro (o pai da cria), diagnóstico, parto previsto, secagem, média de leite e projeção 305 dias.",
    parametros: objeto(
      { vaca: VACA, assunto: opcoes(["reproducao", "leite", "tudo"], "O que ele quer saber.") },
      ["vaca"],
    ),
  },
  {
    nome: "listar_vacas",
    intencao: "consultar_relatorio",
    descricao:
      "Lista as vacas da fazenda por situação, com número, nome, datas (parto, cobertura, parto previsto, secagem), diagnóstico e touro.",
    parametros: objeto(
      {
        filtro: opcoes(
          ["para_secar", "aguardando_diagnostico", "partos_previstos", "prenhes", "vazias", "em_lactacao", "secas", "novilhas", "todas"],
          "para_secar = secagem prevista de 5 dias atrás a 30 dias à frente.",
        ),
      },
      ["filtro"],
    ),
  },
  {
    nome: "relatorio",
    intencao: "consultar_relatorio",
    descricao:
      "Relatório pronto da fazenda: producao (leite por dia), reproducao (partos previstos, secagem, diagnósticos, lactações), producao_e_reproducao, rebanho (quantas vacas e bezerros por situação) ou doses (saldo de sêmen do programa e entregas a confirmar).",
    parametros: objeto(
      {
        tipo: opcoes(["producao", "reproducao", "producao_e_reproducao", "rebanho", "doses"], "Qual relatório."),
        periodo: opcoes(["hoje", "ultimos_dias", "mes_atual_e_passado"], "Só pra produção. Sem período = mês atual e passado."),
        dias: numero("Quantidade de dias quando periodo = ultimos_dias (semana = 7)."),
      },
      ["tipo"],
    ),
  },
  {
    nome: "consultar_financeiro",
    intencao: "consultar_financeiro",
    descricao: "Receitas, despesas, saldo e total por categoria num período.",
    parametros: objeto({
      periodo: opcoes(["hoje", "mes_atual", "ultimos_dias", "mes_atual_e_passado"], "Sem período = mês atual e passado."),
      dias: numero("Quantidade de dias quando periodo = ultimos_dias."),
      tipo: opcoes(["despesa", "receita"], "Só se ele pedir só despesas ou só receitas."),
    }),
  },
  {
    nome: "buscar_vaca",
    intencao: "",
    descricao:
      "Procura a vaca pelo número ou pelo nome. Devolve as exatas e, se não houver, até 3 nomes parecidos pra perguntar ao produtor.",
    parametros: objeto({ texto: texto("O número ou o nome como o produtor falou.") }, ["texto"]),
  },

  // ---------- leite ----------
  {
    nome: "registrar_leite",
    intencao: "registrar_leite",
    descricao: "Lança o leite de uma ou mais vacas. Um item por vaca e ordenha, na ordem em que ele falou.",
    parametros: objeto(
      {
        data: data("Data da pesagem (AAAA-MM-DD). Sem data falada, deixe vazio (= hoje)."),
        periodo: { ...ORDENHA, description: "Ordenha dita uma vez pra todas, só se ele disser." },
        lancamentos: {
          type: "array",
          items: objeto({ vaca: VACA, litros: numero("Litros (kg vale como litro)."), periodo: ORDENHA }, ["vaca", "litros"]),
        },
      },
      ["lancamentos"],
    ),
  },
  {
    nome: "corrigir_leite",
    intencao: "atualizar_registro",
    descricao: "Corrige um lançamento de leite já feito: litros = o valor NOVO.",
    parametros: objeto({ vaca: VACA, data: data(), periodo: ORDENHA, litros: numero("Litros corretos.") }, ["vaca", "litros"]),
  },

  // ---------- reprodução ----------
  {
    nome: "registrar_parto",
    intencao: "registrar_parto",
    descricao: "Registra o parto (abre a lactação nova e cria o bezerro). Precisa da data: se ele não disse, pergunte antes.",
    parametros: objeto(
      {
        vaca: VACA,
        data: data("Data do parto (AAAA-MM-DD)."),
        sexo_cria: opcoes(["macho", "femea", "natimorto"], "Sexo da cria."),
        numero_cria: numero("Número da cria, só se ele disser."),
      },
      ["vaca", "data"],
    ),
  },
  {
    nome: "registrar_cobertura",
    intencao: "registrar_cobertura",
    descricao: "Registra cobertura ou inseminação. Com anterior_nao_segurou, a cobertura atual vira negativa antes.",
    parametros: objeto(
      {
        vaca: VACA,
        data: data("Data da cobertura (AAAA-MM-DD). Sem data falada = hoje."),
        touro: texto("Touro ou sêmen, só se ele disser."),
        anterior_nao_segurou: { type: "boolean", description: "A cobertura anterior não segurou (repetiu cio)." },
      },
      ["vaca", "data"],
    ),
  },
  {
    nome: "diagnosticar_prenhez",
    intencao: "diagnosticar_prenhez",
    descricao: "Resultado do diagnóstico de prenhez da cobertura atual da vaca.",
    parametros: objeto({ vaca: VACA, resultado: opcoes(["positivo", "negativo", "pendente"], "Resultado.") }, ["vaca", "resultado"]),
  },

  // ---------- cadastro ----------
  {
    nome: "cadastrar_vaca",
    intencao: "cadastrar_vaca",
    descricao: "Cadastra uma vaca nova. Sem número, o sistema dá o próximo (ou o da bezerra da mãe).",
    parametros: objeto({
      numero: numero("Número do brinco, só se ele disser."),
      nome: texto("Nome da vaca nova, só se ele disser."),
      mae: texto("A mãe (número ou nome). Nunca pra animal comprado."),
      origem: opcoes(["nascida", "comprada"], "Nasceu na fazenda ou foi comprada."),
      situacao: opcoes(["novilha", "lactacao", "seca"], "Situação produtiva."),
      reproducao: opcoes(["vazia", "prenhe", "vazia_em_servico"], "Situação reprodutiva."),
    }),
  },
  {
    nome: "atualizar_vaca",
    intencao: "atualizar_vaca",
    descricao: "Corrige a situação de uma vaca já cadastrada.",
    parametros: objeto(
      {
        vaca: VACA,
        situacao: opcoes(["novilha", "lactacao", "seca"], "Situação produtiva."),
        reproducao: opcoes(["vazia", "prenhe", "vazia_em_servico"], "Situação reprodutiva."),
      },
      ["vaca"],
    ),
  },
  {
    nome: "promover_bezerra",
    intencao: "outras_acoes",
    descricao: "A bezerra virou vaca: cadastra a novilha com o número da bezerra.",
    parametros: objeto({ numero_bezerra: numero("Número da bezerra.") }, ["numero_bezerra"]),
  },

  // ---------- financeiro ----------
  {
    nome: "registrar_financeiro",
    intencao: "registrar_financeiro",
    descricao: "Lança uma despesa ou receita.",
    parametros: objeto(
      {
        tipo: opcoes(["despesa", "receita"], "Gasto = despesa; venda/recebimento = receita."),
        valor: numero("Valor em reais."),
        categoria: texto("Categoria curta, minúscula, sem acento (ver as regras)."),
        data: data("Data (AAAA-MM-DD). Sem data falada, deixe vazio (= hoje)."),
      },
      ["tipo", "valor", "categoria"],
    ),
  },
  {
    nome: "corrigir_financeiro",
    intencao: "atualizar_financeiro",
    descricao: "Corrige o valor de um lançamento já feito. Precisa de categoria ou data pra achar o lançamento.",
    parametros: objeto(
      {
        tipo: opcoes(["despesa", "receita"], "Tipo do lançamento."),
        categoria: texto("Categoria do lançamento."),
        data: data(),
        valor_novo: numero("Valor correto em reais."),
      },
      ["valor_novo"],
    ),
  },

  // ---------- apagar ----------
  {
    nome: "pedir_exclusao",
    intencao: "deletar_registro",
    descricao:
      "Localiza o lançamento a apagar e devolve a pergunta de confirmação. NÃO apaga: quem apaga é o SIM do produtor.",
    parametros: objeto(
      {
        o_que: opcoes(["leite", "financeiro"], "O que apagar."),
        vaca: VACA,
        data: data(),
        periodo: ORDENHA,
        tipo: opcoes(["despesa", "receita"], "Financeiro: tipo."),
        categoria: texto("Financeiro: categoria."),
      },
      ["o_que"],
    ),
  },

  // ---------- programa e botijão ----------
  {
    nome: "confirmar_doses",
    intencao: "outras_acoes",
    descricao: "O produtor recebeu as doses de sêmen do programa: confirma as entregas pendentes.",
    parametros: objeto({ touro: texto("Touro, só se ele disser.") }),
  },
  {
    nome: "registrar_botijao",
    intencao: "outras_acoes",
    descricao: "Abastecimento do botijão de nitrogênio, com a foto da régua mandada nesta conversa.",
    parametros: objeto(
      { nivel_cm: numero("Nível na régua, em cm."), valor: numero("Valor pago em reais."), data: data("Só se ele disser quando foi.") },
      ["nivel_cm", "valor"],
    ),
  },
];

const PELO_NOME = new Map(FERRAMENTAS.map((f) => [f.nome, f]));
export const ferramenta = (nome: string) => PELO_NOME.get(nome);

/** A vaca como o produtor falou: só dígitos (com "vaca"/"nº" na frente) é número; o resto é nome. */
export function interpretarVaca(valor: unknown): { numero: number } | { nome: string } | null {
  const t = String(valor ?? "").trim();
  if (!t) return null;
  const m = t.match(/^(?:a|o|vaca|brinco|n[ºo°.]?|n[uú]mero)?\s*(\d{1,9})$/i);
  return m ? { numero: Number(m[1]) } : { nome: t };
}

/** A intenção gravada no log: a da primeira ação de registro; senão a da primeira consulta; senão "outro". */
export function intencaoDasChamadas(chamadas: { nome: string; args: Record<string, unknown> }[]): string {
  const intencoes = chamadas.map((c) => {
    const f = ferramenta(c.nome);
    if (!f) return "";
    if (c.nome === "pedir_exclusao" && c.args.o_que === "financeiro") return "deletar_financeiro";
    return f.intencao;
  });
  const consulta = (i: string) => i.startsWith("consultar_");
  return intencoes.find((i) => i && !consulta(i)) ?? intencoes.find(Boolean) ?? "outro";
}
