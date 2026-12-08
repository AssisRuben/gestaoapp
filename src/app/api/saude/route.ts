import { NextResponse } from "next/server";
import { createServiceClient } from "@/lib/supabase/service";

// Saúde do site (público, sem dado de fazenda nenhum).
// - ?vivo=1: só "o servidor responde" — HEALTHCHECK do Dockerfile (banco fora do ar não derruba o
//   contêiner).
// - sem parâmetro: confere o banco e a fila do WhatsApp; 503 se algo está errado. É o endereço do
//   monitor externo (seção 12 de deploy/PLANO_AGENTE_SITE.md) e o que o GitHub Actions lê pra saber
//   se a versão nova entrou no ar.

export const dynamic = "force-dynamic";

// conversa vencida há mais que isso sem ninguém pegar = a fila parou
const FILA_PARADA_MIN = 2;

export async function GET(request: Request) {
  const versao = process.env.VERSAO || "dev";
  if (new URL(request.url).searchParams.has("vivo")) return NextResponse.json({ ok: true, versao });

  const db = createServiceClient();
  const limite = new Date(Date.now() - FILA_PARADA_MIN * 60_000).toISOString();
  const [banco, fila] = await Promise.all([
    db.from("propriedades").select("id", { count: "exact", head: true }),
    db.from("bot_conversas").select("telefone", { count: "exact", head: true }).lt("responder_em", limite),
  ]);

  const problemas: string[] = [];
  if (banco.error) problemas.push("banco fora do ar");
  if (fila.error) problemas.push("fila do WhatsApp sem resposta do banco");
  else if ((fila.count ?? 0) > 0) problemas.push(`${fila.count} conversa(s) do WhatsApp esperando há mais de ${FILA_PARADA_MIN} min`);

  return NextResponse.json(
    { ok: problemas.length === 0, versao, problemas },
    { status: problemas.length ? 503 : 200, headers: { "Cache-Control": "no-store" } },
  );
}
