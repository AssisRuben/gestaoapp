// Roda uma vez quando o servidor do site sobe. Liga a fila do WhatsApp (src/lib/bot-fila.ts,
// deploy/PLANO_AGENTE_SITE.md). BOT_FILA=false desliga (ex.: uma segunda instância só de telas).
export async function register() {
  if (process.env.NEXT_RUNTIME !== "nodejs") return;
  if (process.env.BOT_FILA === "false") return;
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL || !process.env.SUPABASE_SERVICE_ROLE_KEY) {
    console.warn("[bot] fila do WhatsApp desligada: faltam as chaves do Supabase");
    return;
  }
  const { iniciarFila } = await import("./lib/bot-fila");
  iniciarFila();
}
