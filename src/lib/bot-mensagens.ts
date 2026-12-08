// Regras pequenas do atendimento do WhatsApp no site, sem rede nem banco (testadas em
// tests/bot.test.mjs). Plano: deploy/PLANO_AGENTE_SITE.md.

export type TipoMensagem = "texto" | "audio" | "foto";

export type MensagemRecebida = {
  remoteJid: string;
  evolutionId: string;
  tipo: TipoMensagem;
  texto: string;
};

export type LeituraWebhook =
  | { aceita: true; mensagem: MensagemRecebida }
  | { aceita: false; motivo: string };

type Objeto = Record<string, unknown>;
const objeto = (v: unknown): Objeto => (v && typeof v === "object" ? (v as Objeto) : {});
const texto = (v: unknown) => (typeof v === "string" ? v.trim() : "");

/**
 * Lê o webhook da Evolution (v2, evento messages.upsert). Aceita só mensagem de contato (não de
 * grupo nem de status) recebida pela instância do bot. Mensagem enviada pelo próprio número
 * (fromMe) é ignorada sempre: as respostas do bot voltam pelo webhook e virariam um laço.
 */
export function lerWebhookEvolution(corpo: unknown, instancia: string): LeituraWebhook {
  const b = objeto(corpo);
  const evento = texto(b.event).toLowerCase().replace("_", ".");
  if (evento && evento !== "messages.upsert") return { aceita: false, motivo: `evento ${evento}` };
  if (instancia && texto(b.instance) !== instancia) return { aceita: false, motivo: "outra instância" };

  const dados = objeto(b.data);
  const chave = objeto(dados.key);
  const remoteJid = texto(chave.remoteJid);
  const evolutionId = texto(chave.id);
  if (!remoteJid || !evolutionId) return { aceita: false, motivo: "sem remetente" };
  if (remoteJid.endsWith("@g.us") || remoteJid.endsWith("@broadcast")) return { aceita: false, motivo: "grupo ou status" };
  if (chave.fromMe === true) return { aceita: false, motivo: "enviada pelo próprio número" };

  const msg = objeto(dados.message);
  const tipoEvolution = texto(dados.messageType);
  if (tipoEvolution === "audioMessage" || msg.audioMessage) {
    return { aceita: true, mensagem: { remoteJid, evolutionId, tipo: "audio", texto: "" } };
  }
  if (tipoEvolution === "imageMessage" || msg.imageMessage) {
    return {
      aceita: true,
      mensagem: { remoteJid, evolutionId, tipo: "foto", texto: texto(objeto(msg.imageMessage).caption) },
    };
  }
  const escrito = texto(msg.conversation) || texto(objeto(msg.extendedTextMessage).text);
  if (!escrito) return { aceita: false, motivo: `tipo ${tipoEvolution || "desconhecido"} sem texto` };
  return { aceita: true, mensagem: { remoteJid, evolutionId, tipo: "texto", texto: escrito } };
}

/**
 * A mesma chave do banco (_telefone_chave, 0024): só dígitos, com 55, sem o nono dígito do
 * celular — o JID do WhatsApp de muitos celulares vem sem ele.
 */
export function chaveTelefone(telefone: string): string {
  let d = telefone.split("@")[0].replace(/\D/g, "");
  if (d.length === 10 || d.length === 11) d = `55${d}`;
  if (d.length === 13 && d.startsWith("55") && d[4] === "9") d = d.slice(0, 4) + d.slice(5);
  return d;
}

const semAcento = (t: string) => t.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

/**
 * Resposta à pergunta de exclusão. "não" ganha de "sim" ("pode não"); nem um nem outro = null.
 * Mesmas palavras do nó "Processar Confirmação Delete" do n8n.
 */
export function interpretarConfirmacao(mensagem: string): "sim" | "nao" | null {
  const t = semAcento(mensagem);
  if (/\b(nao|cancela|cancelar|negativo)\b/.test(t)) return "nao";
  if (/\b(sim|confirma|confirmo|confirmar|pode)\b/.test(t)) return "sim";
  return null;
}

export type MensagemDoLote = {
  id: number;
  tipo: TipoMensagem;
  texto: string | null;
  midia_path: string | null;
  foto_usada: boolean;
};

export type Lote = {
  /** o que o produtor disse, na ordem, uma mensagem por linha */
  texto: string;
  /** a última mensagem do lote foi áudio: a resposta vai em áudio (como no bot de hoje) */
  responderEmAudio: boolean;
  /** foto guardada e ainda não usada num abastecimento */
  fotoDisponivel: boolean;
  /** o lote é só foto, sem nada escrito ou falado */
  soFotoSemLegenda: boolean;
};

export const AUDIO_NAO_ENTENDIDO = "[áudio que não deu pra entender]";

/** Junta as mensagens que chegaram desde a última resposta. */
export function montarLote(mensagens: MensagemDoLote[]): Lote {
  const linhas: string[] = [];
  let fotoDisponivel = false;
  for (const m of mensagens) {
    const t = (m.texto ?? "").trim();
    if (m.tipo === "foto") {
      if (m.midia_path && !m.foto_usada) fotoDisponivel = true;
      linhas.push(t ? `[foto] ${t}` : "[foto]");
    } else if (m.tipo === "audio") {
      linhas.push(t || AUDIO_NAO_ENTENDIDO);
    } else if (t) {
      linhas.push(t);
    }
  }
  const ultima = mensagens.at(-1);
  return {
    texto: linhas.join("\n"),
    responderEmAudio: ultima?.tipo === "audio",
    fotoDisponivel,
    soFotoSemLegenda: mensagens.length > 0 && mensagens.every((m) => m.tipo === "foto" && !(m.texto ?? "").trim()),
  };
}

export const SIMULADOR_PREFIXO = "simulador:";
export const ehSimulador = (remoteJid: string) => remoteJid.startsWith(SIMULADOR_PREFIXO);
