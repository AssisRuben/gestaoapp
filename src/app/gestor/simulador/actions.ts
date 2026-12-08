"use server";

import { randomUUID } from "node:crypto";
import { isGestor, semAcessoGestor } from "@/lib/propriedade";
import { createServiceClient } from "@/lib/supabase/service";
import { chaveTelefone, SIMULADOR_PREFIXO } from "@/lib/bot-mensagens";
import { acordarFila } from "@/lib/bot-fila";

// Simulador do atendimento do WhatsApp (só gestor): a mensagem entra na mesma fila do webhook
// (bot_receber_mensagem, 0075) com remoteJid "simulador:<telefone>" — a resposta não sai pelo
// WhatsApp, fica só na conversa. Grava de verdade na fazenda do número escolhido.

const ESPERA_S = 3;

export type MensagemSimulada = { id: number; direcao: "entrada" | "saida"; texto: string; quando: string };

export async function enviarMensagemSimulada(
  telefone: string,
  texto: string,
): Promise<{ error?: string }> {
  if (!(await isGestor())) return { error: await semAcessoGestor() };
  const t = texto.trim();
  if (!t) return { error: "Escreva a mensagem." };
  if (t.length > 2000) return { error: "Mensagem longa demais." };

  const { data, error } = await createServiceClient().rpc("bot_receber_mensagem", {
    p_remote_jid: `${SIMULADOR_PREFIXO}${telefone}`,
    p_evolution_id: `simulador-${randomUUID()}`,
    p_tipo: "texto",
    p_texto: t,
    p_espera_segundos: ESPERA_S,
  });
  if (error) return { error: error.message };
  if (data?.situacao === "desativado") return { error: "Esse número está desativado." };
  if (data?.situacao !== "ok") return { error: "Esse número não está cadastrado em nenhuma fazenda." };
  acordarFila(ESPERA_S * 1000 + 500);
  return {};
}

export async function lerConversaSimulada(telefone: string): Promise<MensagemSimulada[]> {
  if (!(await isGestor())) return [];
  const { data } = await createServiceClient()
    .from("bot_mensagens")
    .select("id, direcao, texto, created_at")
    .eq("telefone", chaveTelefone(telefone))
    .order("id", { ascending: false })
    .limit(40);
  // saída sem texto = silêncio por limite diário (marca o lote como encerrado): não é balão
  return (data ?? [])
    .filter((m) => m.direcao === "entrada" || m.texto)
    .reverse()
    .map((m) => ({
    id: m.id,
    direcao: m.direcao,
    texto: m.texto ?? "",
    quando: m.created_at,
  }));
}
