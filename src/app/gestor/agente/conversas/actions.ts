"use server";

import { isGestor, semAcessoGestor } from "@/lib/propriedade";
import { createClient } from "@/lib/supabase/server";
import { enviarTexto } from "@/lib/bot-whatsapp";
import { acordarFila } from "@/lib/bot-fila";

// Conversas do agente do WhatsApp e intervenção do gestor (0076). Tudo pela sessão do gestor: as
// funções gestor_* do banco conferem _eh_gestor().

export type ConversaResumo = {
  telefone: string;
  propriedade_id: string | null;
  nome_propriedade: string | null;
  ensaio: boolean;
  ultima_em: string | null;
  ultima_direcao: "entrada" | "saida" | null;
  ultimo_texto: string | null;
  ultimo_tipo: "texto" | "audio" | "foto" | null;
  aguardando: boolean;
  humano_ate: string | null;
  humano_nome: string | null;
  // 0077 (opcionais: a tela funciona antes da migration, só com as conversas)
  municipio?: string | null;
  /** false = número ativo que ainda não falou com o agente do site */
  tem_conversa?: boolean;
  ultimo_autor?: string | null;
  mensagens_7d?: number;
  /** última interação registrada em interacoes_log (inclui a época do n8n) */
  ultimo_uso?: string | null;
};

export type MensagemConversa = {
  id: number;
  direcao: "entrada" | "saida";
  tipo: "texto" | "audio" | "foto";
  texto: string | null;
  autor_nome: string | null;
  created_at: string;
};

export async function listarConversas(): Promise<{ conversas: ConversaResumo[]; error?: string }> {
  if (!(await isGestor())) return { conversas: [], error: await semAcessoGestor() };
  const { data, error } = await (await createClient()).rpc("gestor_listar_conversas", { p_limite: 300 });
  if (error) return { conversas: [], error: error.message };
  return { conversas: (data ?? []) as ConversaResumo[] };
}

export async function lerConversa(telefone: string): Promise<MensagemConversa[]> {
  if (!(await isGestor())) return [];
  const { data } = await (await createClient()).rpc("gestor_ler_conversa", { p_telefone: telefone, p_limite: 120 });
  return (data ?? []) as MensagemConversa[];
}

/** Assume (agente calado por 2 h) ou devolve ao agente, que responde o que tiver ficado pendente. */
export async function assumirConversa(telefone: string, assumir: boolean): Promise<{ error?: string }> {
  if (!(await isGestor())) return { error: await semAcessoGestor() };
  const { data, error } = await (await createClient()).rpc("gestor_assumir_conversa", {
    p_telefone: telefone,
    p_assumir: assumir,
  });
  if (error) return { error: error.message };
  if (!data?.ok) return { error: data?.mensagem ?? "Não deu pra mudar a conversa." };
  if (!assumir) acordarFila(500);
  return {};
}

/**
 * Responde como gestor: assume a conversa ANTES de enviar (o agente não responde junto), envia pelo
 * WhatsApp e grava. Se o WhatsApp recusar, nada é gravado e a conversa continua com o gestor.
 */
export async function responderConversa(telefone: string, texto: string): Promise<{ error?: string }> {
  if (!(await isGestor())) return { error: await semAcessoGestor() };
  const t = texto.trim();
  if (!t) return { error: "Escreva a mensagem." };
  if (t.length > 3000) return { error: "Mensagem longa demais (máximo 3000 letras)." };

  const db = await createClient();
  const { data: conversa, error } = await db.rpc("gestor_assumir_conversa", { p_telefone: telefone, p_assumir: true });
  if (error) return { error: error.message };
  if (!conversa?.ok) return { error: conversa?.mensagem ?? "Conversa não encontrada." };

  let evolutionId: string | null = null;
  if (!conversa.ensaio) {
    try {
      evolutionId = await enviarTexto(String(conversa.remote_jid), t);
    } catch (e) {
      console.error("[gestor] resposta não saiu pelo WhatsApp", e);
      return { error: "O WhatsApp não aceitou a mensagem agora. Ela não foi enviada; tente de novo." };
    }
  }

  const { data: gravada, error: erroGravar } = await db.rpc("gestor_gravar_resposta", {
    p_telefone: telefone,
    p_texto: t,
    p_evolution_id: evolutionId,
  });
  if (erroGravar || !gravada?.ok) {
    // já saiu pelo WhatsApp: avisa sem sugerir reenviar
    console.error("[gestor] resposta enviada mas não gravada", erroGravar?.message ?? gravada);
    return { error: "A mensagem foi enviada, mas não ficou registrada na conversa." };
  }
  return {};
}
