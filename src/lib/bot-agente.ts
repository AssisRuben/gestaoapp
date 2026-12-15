// Laço do agente do WhatsApp: manda a conversa pro modelo, executa as ferramentas que ele pedir,
// devolve o resultado e repete até ele responder (máx. MAX_VOLTAS). Sem rede nem banco: quem chama
// passa o modelo e o executor (bot-agente-openai.ts), e os testes passam um modelo falso
// (tests/bot.test.mjs). Formato das mensagens: Responses API da OpenAI.

export type Item = Record<string, unknown>;
export type ChamarModelo = (input: Item[]) => Promise<{ output: Item[] }>;
export type Executar = (nome: string, args: Record<string, unknown>) => Promise<string>;
export type Chamada = { nome: string; args: Record<string, unknown>; resultado: string };

export const MAX_VOLTAS = 8;

export async function rodarAgente(p: {
  contexto: string;
  historico: { direcao: "entrada" | "saida"; texto: string }[];
  mensagem: string;
  chamarModelo: ChamarModelo;
  executar: Executar;
  maxVoltas?: number;
  /** onde as chamadas são anotadas: quem chama enxerga o que já foi executado mesmo se der erro */
  chamadas?: Chamada[];
  /**
   * Resposta pronta sem a 2ª volta do modelo: se na 1ª volta ele pediu UMA ferramenta só e esta
   * função devolver um texto (ex.: relatório que o banco já escreveu), esse texto é a resposta.
   * Reescrever palavra por palavra um relatório longo custava ~10 s (08/12/2026).
   */
  passarDireto?: (nome: string, resultado: string) => string | null;
  /** acabamento da resposta final (padrão: formato do WhatsApp, até 3000 letras) */
  formatar?: (texto: string) => string;
}): Promise<{ texto: string | null; chamadas: Chamada[]; motivo: string }> {
  const input: Item[] = [
    { role: "developer", content: p.contexto },
    ...p.historico.map((h) => ({
      role: h.direcao === "entrada" ? "user" : "assistant",
      content: h.direcao === "saida" ? encurtarResposta(h.texto) : h.texto,
    })),
    { role: "user", content: p.mensagem },
  ];
  const chamadas: Chamada[] = p.chamadas ?? [];
  const formatar = p.formatar ?? limparResposta;

  for (let volta = 0; volta < (p.maxVoltas ?? MAX_VOLTAS); volta++) {
    const { output } = await p.chamarModelo(input);
    const pedidos = output.filter((o) => o.type === "function_call");
    if (!pedidos.length) {
      const textos: string[] = [];
      let recusa = false;
      for (const o of output) {
        if (o.type !== "message" || !Array.isArray(o.content)) continue;
        for (const c of o.content as Item[]) {
          if (c.type === "output_text" && typeof c.text === "string") textos.push(c.text);
          if (c.type === "refusal") recusa = true;
        }
      }
      const texto = formatar(textos.join("\n"));
      return { texto: texto || null, chamadas, motivo: recusa ? "recusa" : texto ? "fim" : "vazia" };
    }

    input.push(...output);
    for (const pedido of pedidos) {
      const nome = String(pedido.name ?? "");
      let args: Record<string, unknown> = {};
      let resultado: string;
      try {
        args = JSON.parse(String(pedido.arguments || "{}"));
        resultado = await p.executar(nome, args);
      } catch (e) {
        // erro de argumento ou de execução volta como texto: o modelo explica ou tenta de outro jeito
        resultado = `Erro: ${e instanceof Error ? e.message : "falha na ferramenta"}`;
      }
      chamadas.push({ nome, args, resultado });
      input.push({ type: "function_call_output", call_id: pedido.call_id, output: resultado });
    }

    if (volta === 0 && pedidos.length === 1 && p.passarDireto) {
      const ultima = chamadas[chamadas.length - 1];
      const direto = p.passarDireto(ultima.nome, ultima.resultado);
      if (direto) return { texto: formatar(direto), chamadas, motivo: "direto" };
    }
  }
  return { texto: null, chamadas, motivo: "voltas demais" };
}

export const LIMITE_HISTORICO = 300;
export const MARCA_OMITIDA = "… [resposta longa omitida — pra dado atual, consulte de novo]";

/**
 * Resposta antiga longa entra no histórico só com o começo. Com o relatório inteiro à mão, o modelo
 * copiava a resposta anterior em vez de consultar (lento e com dado velho: "relatório reprodutivo"
 * repetido em 08/12/2026 levou 15 s sem nenhuma consulta). Menos texto também deixa cada volta mais rápida.
 */
export function encurtarResposta(texto: string) {
  if (texto.length <= LIMITE_HISTORICO) return texto;
  const corte = texto.lastIndexOf(" ", 200);
  return texto.slice(0, corte > 100 ? corte : 200).trimEnd() + MARCA_OMITIDA;
}

/** Formato do WhatsApp: negrito com um asterisco, sem títulos markdown, tamanho limitado. */
export function limparResposta(t: string) {
  return t
    .replace(/\*\*(.+?)\*\*/g, "*$1*")
    .replace(/__(.+?)__/g, "_$1_")
    .replace(/^#+\s*/gm, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim()
    .slice(0, 3000);
}

/**
 * Sem resposta do modelo (recusa, vazia, voltas demais), mas com algo gravado: o produtor precisa
 * saber o que entrou. Junta as mensagens das ferramentas de registro.
 */
export function resumoDasChamadas(chamadas: Chamada[], consultas: Set<string>): string | null {
  const linhas = chamadas
    .filter((c) => !consultas.has(c.nome))
    .map((c) => {
      try {
        const r = JSON.parse(c.resultado) as { mensagem?: unknown };
        return typeof r.mensagem === "string" ? r.mensagem : null;
      } catch {
        return null;
      }
    })
    .filter((l): l is string => !!l);
  return linhas.length ? linhas.join("\n") : null;
}
