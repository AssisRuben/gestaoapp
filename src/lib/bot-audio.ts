import "server-only";

// Voz do WhatsApp pela OpenAI: transcrição (Whisper, como no n8n) e resposta falada (mesma voz e
// instrução do nó "Gerar Áudio (OpenAI TTS)").

function chave() {
  const k = process.env.OPENAI_API_KEY;
  if (!k) throw new Error("OPENAI_API_KEY não está configurada");
  return k;
}

export async function transcrever(base64: string, mimetype: string): Promise<string> {
  const tipo = mimetype.split(";")[0].trim() || "audio/ogg";
  const extensao = tipo.includes("mpeg") ? "mp3" : tipo.includes("mp4") ? "m4a" : "ogg";
  const form = new FormData();
  form.append("model", "whisper-1");
  form.append("language", "pt");
  form.append("file", new Blob([Buffer.from(base64, "base64")], { type: tipo }), `audio.${extensao}`);
  const r = await fetch("https://api.openai.com/v1/audio/transcriptions", {
    method: "POST",
    headers: { Authorization: `Bearer ${chave()}` },
    body: form,
    signal: AbortSignal.timeout(60_000),
  });
  if (!r.ok) throw new Error(`Whisper ${r.status}: ${(await r.text()).slice(0, 300)}`);
  const j = (await r.json()) as { text?: string };
  return (j.text ?? "").trim();
}

/** Devolve o mp3 em base64. */
export async function falar(texto: string): Promise<string> {
  const r = await fetch("https://api.openai.com/v1/audio/speech", {
    method: "POST",
    headers: { Authorization: `Bearer ${chave()}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      model: "gpt-4o-mini-tts",
      voice: "alloy",
      input: texto,
      instructions:
        "Fale em português brasileiro, com pronúncia e sotaque naturais de um brasileiro, sem nenhum traço de sotaque americano ou estrangeiro. Ritmo calmo e claro, como alguém explicando algo pra um produtor rural.",
      response_format: "mp3",
    }),
    signal: AbortSignal.timeout(60_000),
  });
  if (!r.ok) throw new Error(`TTS ${r.status}: ${(await r.text()).slice(0, 300)}`);
  return Buffer.from(await r.arrayBuffer()).toString("base64");
}
