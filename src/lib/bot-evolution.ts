import "server-only";
import { ehSimulador } from "./bot-mensagens";

// Conversa com a Evolution API (v2): enviar texto e áudio, baixar a mídia recebida.
// A instância "Gestao Pec" não manda o base64 no webhook (16/11/2026), por isso a mídia é pedida
// em getBase64FromMediaMessage. Conversa do simulador do gestor (remoteJid "simulador:...") nunca
// sai pelo WhatsApp.

export const instanciaEvolution = () => process.env.EVOLUTION_INSTANCIA || "Gestao Pec";

function configuracao() {
  const url = (process.env.EVOLUTION_URL || "").replace(/\/$/, "");
  const apikey = process.env.EVOLUTION_APIKEY || "";
  if (!url || !apikey) throw new Error("EVOLUTION_URL e EVOLUTION_APIKEY não estão configuradas");
  return { url, apikey, instancia: encodeURIComponent(instanciaEvolution()) };
}

async function chamar(caminho: string, corpo: unknown): Promise<Record<string, unknown>> {
  const { url, apikey, instancia } = configuracao();
  const r = await fetch(`${url}/${caminho}/${instancia}`, {
    method: "POST",
    headers: { "Content-Type": "application/json", apikey },
    body: JSON.stringify(corpo),
    signal: AbortSignal.timeout(30_000),
  });
  const texto = await r.text();
  if (!r.ok) throw new Error(`Evolution ${caminho} ${r.status}: ${texto.slice(0, 300)}`);
  try {
    return JSON.parse(texto);
  } catch {
    return {};
  }
}

const idEnviado = (r: Record<string, unknown>) => {
  const chave = r.key as { id?: unknown } | undefined;
  return typeof chave?.id === "string" ? chave.id : null;
};

/** Devolve o id da mensagem no WhatsApp (null no simulador). */
export async function enviarTexto(remoteJid: string, texto: string): Promise<string | null> {
  if (ehSimulador(remoteJid)) return null;
  return idEnviado(await chamar("message/sendText", { number: remoteJid, text: texto }));
}

/** Áudio em base64 (mp3). Devolve o id da mensagem no WhatsApp (null no simulador). */
export async function enviarAudio(remoteJid: string, base64: string): Promise<string | null> {
  if (ehSimulador(remoteJid)) return null;
  return idEnviado(await chamar("message/sendWhatsAppAudio", { number: remoteJid, audio: base64 }));
}

export async function baixarMidia(evolutionId: string): Promise<{ base64: string; mimetype: string }> {
  const r = await chamar("chat/getBase64FromMediaMessage", { message: { key: { id: evolutionId } }, convertToMp4: false });
  const base64 = typeof r.base64 === "string" ? r.base64 : "";
  if (!base64) throw new Error("a Evolution não devolveu a mídia");
  return { base64, mimetype: typeof r.mimetype === "string" ? r.mimetype : "" };
}
