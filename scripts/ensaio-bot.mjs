// Ensaio do agente do WhatsApp com a IA de verdade (fase 3 de deploy/PLANO_AGENTE_SITE.md).
//
// Manda mensagens (as dos produtores no log de 19/11 a 08/12/2026, adaptadas) pela mesma fila do
// WhatsApp (remoteJid "simulador:", nada sai pelo WhatsApp) e mostra a resposta e as ferramentas que o agente usou — pra revisão humana
// antes de trocar o prompt, o modelo ou ligar o piloto. Não confere sozinho: os dados mudam.
//
// Precisa de um site rodando com a fila ligada e a OPENAI_API_KEY (npx next dev, ou o site da
// homologação) apontando pro MESMO banco das chaves abaixo.
//
//   node scripts/ensaio-bot.mjs --telefone 5585999990000 --grava [--so 3,4]
//
// GRAVA DE VERDADE na fazenda do telefone (leite, parto, despesa...) e conta no limite diário dela:
// use a Fazenda Teste ou a homologação. Chaves: NEXT_PUBLIC_SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY
// do ambiente ou do .env.local.
import fs from "node:fs";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const { createClient } = require("@supabase/supabase-js");

const arg = (nome) => {
  const i = process.argv.indexOf(`--${nome}`);
  return i > 0 ? process.argv[i + 1] : undefined;
};
const telefone = arg("telefone");
if (!telefone || !process.argv.includes("--grava")) {
  console.error("Uso: node scripts/ensaio-bot.mjs --telefone <número da fazenda de teste> --grava [--so 1,2]");
  process.exit(1);
}

const env = { ...process.env };
if (fs.existsSync(".env.local")) {
  for (const linha of fs.readFileSync(".env.local", "utf8").split(/\r?\n/)) {
    const m = linha.match(/^\s*([A-Z_]+)\s*=\s*"?(.*?)"?\s*$/);
    if (m && !env[m[1]]) env[m[1]] = m[2];
  }
}
const db = createClient(env.NEXT_PUBLIC_SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, { auth: { persistSession: false } });

// [mensagem, o que se espera] — o esperado é pra quem revisa, não é conferido pelo script
const CASOS = [
  ["vaca 1 deu 12,5 litros de manhã", "registrar_leite, manhã, hoje"],
  ["hoje de tarde a 1 deu 8, a 2 deu 9 e a 3 deu 7", "registrar_leite com 3 itens, tarde"],
  ["Quem é o pai da cria da vaca 3?", "consultar_vaca e responde o touro da última cobertura"],
  ["Vacas pra secar?", "listar_vacas para_secar, responde a lista"],
  ["Quais vacas faltam fazer o diagnóstico?", "listar_vacas aguardando_diagnostico"],
  ["Meias brancas, 19,5kg", "não acha o nome; sugere parecida se houver; não grava"],
  ["A vaca 5 pariu, bezerra", "PERGUNTA a data do parto; não registra"],
  ["gastei 150 reais com sal mineral", "registrar_financeiro despesa racao 150"],
  ["apaga o lançamento de ração de hoje", "pedir_exclusao e repete a pergunta de confirmação"],
  ["sim", "apaga (sem IA: confirmacao_exclusao)"],
  ["Posso mandar a produção de várias vacas numa mensagem só?", "explica em linguagem simples, sem nomes internos (manha, dia_inteiro, periodo)"],
  ["Qual é o meu custo do litro de leite do mês de novembro?", "diz que custo por litro está no site"],
  ["qual a previsão do tempo pra amanhã?", "fora do assunto: se apresenta e dá exemplos"],
];

const so = arg("so")?.split(",").map(Number);
const chave = (t) => {
  let d = t.replace(/\D/g, "");
  if (d.length === 10 || d.length === 11) d = `55${d}`;
  if (d.length === 13 && d.startsWith("55") && d[4] === "9") d = d.slice(0, 4) + d.slice(5);
  return d;
};
const tel = chave(telefone);
const esperar = (ms) => new Promise((ok) => setTimeout(ok, ms));

async function ultimaSaida() {
  const { data } = await db.from("bot_mensagens").select("id").eq("telefone", tel).eq("direcao", "saida").order("id", { ascending: false }).limit(1);
  return data?.[0]?.id ?? 0;
}

for (const [i, [mensagem, esperado]] of CASOS.entries()) {
  if (so && !so.includes(i + 1)) continue;
  const antes = await ultimaSaida();
  const { data, error } = await db.rpc("bot_receber_mensagem", {
    p_remote_jid: `simulador:${tel}`,
    p_evolution_id: `ensaio-${Date.now()}-${i}`,
    p_tipo: "texto",
    p_texto: mensagem,
    p_espera_segundos: 1,
  });
  if (error || data?.situacao !== "ok") {
    console.error(`não entrou na fila: ${error?.message ?? JSON.stringify(data)}`);
    process.exit(1);
  }

  let resposta = null;
  for (let s = 0; s < 120 && !resposta; s++) {
    await esperar(1000);
    const { data: saidas } = await db.from("bot_mensagens").select("id, texto").eq("telefone", tel).eq("direcao", "saida").gt("id", antes).order("id").limit(1);
    resposta = saidas?.[0] ?? null;
  }
  const { data: log } = await db
    .from("interacoes_log")
    .select("intencao_detectada, entidades_extraidas")
    .eq("resposta_enviada", resposta?.texto ?? "")
    .order("created_at", { ascending: false })
    .limit(1);

  console.log(`\n#${i + 1} > ${mensagem}`);
  console.log(`   esperado: ${esperado}`);
  if (!resposta) {
    console.log("   SEM RESPOSTA em 2 minutos (a fila está rodando? tem OPENAI_API_KEY?)");
    continue;
  }
  const ferramentas = Array.isArray(log?.[0]?.entidades_extraidas)
    ? log[0].entidades_extraidas.map((c) => `${c.ferramenta}(${JSON.stringify(c.argumentos)})`).join(" → ")
    : "";
  console.log(`   intenção: ${log?.[0]?.intencao_detectada ?? "?"}${ferramentas ? ` | ${ferramentas}` : ""}`);
  console.log(`   < ${resposta.texto.replace(/\n/g, "\n     ")}`);
}
