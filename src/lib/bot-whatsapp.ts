import "server-only";
import * as evolution from "./bot-evolution";

// Canal do WhatsApp. Hoje só a Evolution; a API oficial da Meta entra como outro provedor aqui
// (WHATSAPP_PROVEDOR, seção 12 de deploy/PLANO_AGENTE_SITE.md) sem mexer na fila nem no agente.

type Provedor = {
  enviarTexto(remoteJid: string, texto: string): Promise<string | null>;
  enviarAudio(remoteJid: string, base64: string): Promise<string | null>;
  baixarMidia(id: string): Promise<{ base64: string; mimetype: string }>;
};

const PROVEDORES: Record<string, Provedor> = { evolution };

function provedor(): Provedor {
  const nome = process.env.WHATSAPP_PROVEDOR || "evolution";
  const p = PROVEDORES[nome];
  if (!p) throw new Error(`WHATSAPP_PROVEDOR desconhecido: ${nome}`);
  return p;
}

export const enviarTexto = (remoteJid: string, texto: string) => provedor().enviarTexto(remoteJid, texto);
export const enviarAudio = (remoteJid: string, base64: string) => provedor().enviarAudio(remoteJid, base64);
export const baixarMidia = (id: string) => provedor().baixarMidia(id);
