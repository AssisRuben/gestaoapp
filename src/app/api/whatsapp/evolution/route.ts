import { timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";
import { createServiceClient } from "@/lib/supabase/service";
import { chaveTelefone, lerWebhookEvolution } from "@/lib/bot-mensagens";
import { instanciaEvolution } from "@/lib/bot-evolution";
import { enviarTexto } from "@/lib/bot-whatsapp";
import { acordarFila } from "@/lib/bot-fila";

// Webhook da Evolution (evento MESSAGES_UPSERT, sem "webhook by events"):
//   https://<site>/api/whatsapp/evolution?token=<WHATSAPP_WEBHOOK_TOKEN>
// Responde na hora: só grava a mensagem na fila (bot_receber_mensagem, 0075) e acorda o worker,
// que responde depois de ESPERA_S sem mensagem nova. BOT_LIGADO=true liga; BOT_SO_TELEFONES
// (lista separada por vírgula) restringe a alguns números no piloto.

const ESPERA_S = 8;

function tokenCerto(recebido: string | null) {
  const esperado = process.env.WHATSAPP_WEBHOOK_TOKEN || "";
  if (!esperado || !recebido) return false;
  const a = Buffer.from(recebido);
  const b = Buffer.from(esperado);
  return a.length === b.length && timingSafeEqual(a, b);
}

function liberadoNoPiloto(remoteJid: string) {
  const lista = (process.env.BOT_SO_TELEFONES || "").split(",").map((t) => t.trim()).filter(Boolean);
  return !lista.length || lista.map(chaveTelefone).includes(chaveTelefone(remoteJid));
}

// mensagem que não entra na fila: o motivo vai pro log do Easypanel (ajuda a configurar o piloto).
// Envio do próprio número é o caso comum (as respostas do bot voltam pelo webhook): não polui o log.
function ignorar(motivo: string) {
  if (motivo !== "enviada pelo próprio número") console.info(`[bot] webhook ignorado: ${motivo}`);
  return NextResponse.json({ ignorada: motivo });
}

export async function POST(request: Request) {
  if (!tokenCerto(new URL(request.url).searchParams.get("token"))) {
    console.warn("[bot] webhook recusado: token ausente ou diferente de WHATSAPP_WEBHOOK_TOKEN");
    return NextResponse.json({ error: "não autorizado" }, { status: 401 });
  }
  if (process.env.BOT_LIGADO !== "true") return ignorar("bot desligado (BOT_LIGADO)");

  let corpo: unknown;
  try {
    corpo = await request.json();
  } catch {
    return NextResponse.json({ error: "corpo inválido" }, { status: 400 });
  }

  const leitura = lerWebhookEvolution(corpo, instanciaEvolution());
  if (!leitura.aceita) return ignorar(leitura.motivo);
  const m = leitura.mensagem;
  if (!liberadoNoPiloto(m.remoteJid)) return ignorar(`fora do piloto (${chaveTelefone(m.remoteJid)})`);

  const { data, error } = await createServiceClient().rpc("bot_receber_mensagem", {
    p_remote_jid: m.remoteJid,
    p_evolution_id: m.evolutionId,
    p_tipo: m.tipo,
    p_texto: m.texto,
    p_espera_segundos: ESPERA_S,
  });
  if (error) {
    // 500: a Evolution tenta de novo; a mensagem repetida é ignorada pelo evolution_id
    console.error("[bot] receber", error.message);
    return NextResponse.json({ error: "falha ao gravar" }, { status: 500 });
  }

  if (data?.situacao === "ok") acordarFila(ESPERA_S * 1000 + 500);
  if (data?.situacao === "desativado") {
    try {
      await enviarTexto(m.remoteJid, data.mensagem);
    } catch (e) {
      console.error("[bot] aviso de acesso desativado", e);
    }
  }
  return NextResponse.json({ situacao: data?.situacao ?? "?" });
}
