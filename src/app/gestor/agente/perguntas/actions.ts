"use server";

import { isGestor, semAcessoGestor } from "@/lib/propriedade";
import { responderPergunta, type ConsultaFeita, type TurnoPergunta } from "@/lib/gestor-perguntas";

export type RespostaPergunta = { texto?: string; consultas?: ConsultaFeita[]; error?: string };

export async function perguntarAoBanco(pergunta: string, anteriores: TurnoPergunta[]): Promise<RespostaPergunta> {
  if (!(await isGestor())) return { error: await semAcessoGestor() };
  const p = pergunta.trim();
  if (!p) return { error: "Escreva a pergunta." };
  if (p.length > 2000) return { error: "Pergunta longa demais." };
  try {
    return await responderPergunta(
      p,
      anteriores.slice(-4).map((t) => ({ pergunta: t.pergunta.slice(0, 2000), resposta: t.resposta.slice(0, 4000) })),
    );
  } catch (e) {
    console.error("[gestor] pergunta", e);
    return { error: "Não consegui responder agora (falha na IA ou no banco). Tente de novo." };
  }
}
