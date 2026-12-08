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
}): Promise<{ texto: string | null; chamadas: Chamada[]; motivo: string }> {
  const input: Item[] = [
    { role: "developer", content: p.contexto },
    ...p.historico.map((h) => ({ role: h.direcao === "entrada" ? "user" : "assistant", content: h.texto })),
    { role: "user", content: p.mensagem },
  ];
  const chamadas: Chamada[] = p.chamadas ?? [];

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
      const texto = limparResposta(textos.join("\n"));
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
  }
  return { texto: null, chamadas, motivo: "voltas demais" };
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
