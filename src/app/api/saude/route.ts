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

  // variável que falta no Environment do Easypanel aparece pelo nome (sem ela o site e a fila quebram)
  const faltando = ["NEXT_PUBLIC_SUPABASE_URL", "SUPABASE_SERVICE_ROLE_KEY", "OPENAI_API_KEY"].filter((v) => !process.env[v]);
  if (faltando.includes("NEXT_PUBLIC_SUPABASE_URL") || faltando.includes("SUPABASE_SERVICE_ROLE_KEY")) {
    return NextResponse.json(
      { ok: false, versao, problemas: [`faltam variáveis no Environment: ${faltando.join(", ")}`] },
      { status: 503, headers: { "Cache-Control": "no-store" } },
    );
  }

  const db = createServiceClient();
  const limite = new Date(Date.now() - FILA_PARADA_MIN * 60_000).toISOString();
  const [banco, fila] = await Promise.all([
    db.from("propriedades").select("id", { count: "exact", head: true }),
    db.from("bot_conversas").select("telefone", { count: "exact", head: true }).lt("responder_em", limite),
  ]);

  const problemas: string[] = [];
  if (faltando.length) problemas.push(`falta no Environment: ${faltando.join(", ")} (o WhatsApp responde só com o eco)`);
  if (banco.error) problemas.push("banco fora do ar");
  if (fila.error) problemas.push("fila do WhatsApp sem resposta do banco");
  else if ((fila.count ?? 0) > 0) problemas.push(`${fila.count} conversa(s) do WhatsApp esperando há mais de ${FILA_PARADA_MIN} min`);

  // configuração do WhatsApp sem nenhum segredo (só "tem ou não tem"), pra conferir o Environment
  const whatsapp = {
    ligado: process.env.BOT_LIGADO === "true",
    evolution: Boolean(process.env.EVOLUTION_URL && process.env.EVOLUTION_APIKEY),
    instancia: process.env.EVOLUTION_INSTANCIA || "Gestao Pec",
    token_webhook: Boolean(process.env.WHATSAPP_WEBHOOK_TOKEN),
    piloto: (process.env.BOT_SO_TELEFONES || "").split(",").filter((t) => t.trim()).length || "todos",
    ia: Boolean(process.env.OPENAI_API_KEY) && process.env.BOT_ATENDENTE !== "eco",
  };
  if (whatsapp.ligado && (!whatsapp.evolution || !whatsapp.token_webhook)) {
    problemas.push("BOT_LIGADO=true sem EVOLUTION_URL/EVOLUTION_APIKEY ou WHATSAPP_WEBHOOK_TOKEN");
  }

  return NextResponse.json(
    { ok: problemas.length === 0, versao, problemas, whatsapp },
    { status: problemas.length ? 503 : 200, headers: { "Cache-Control": "no-store" } },
  );
}
