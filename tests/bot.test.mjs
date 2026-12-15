// Atendimento do WhatsApp no site (src/lib/bot-mensagens.ts): leitura do webhook da Evolution,
// chave do telefone (a mesma do banco), SIM/NÃO da exclusão e o lote de mensagens.
import { carregar, ok, terminar } from "./ts.mjs";

const bot = await carregar("bot-mensagens");
const INST = "Gestao Pec";

const webhook = (data, extra = {}) => ({ event: "messages.upsert", instance: INST, data, ...extra });
const chave = (id, remoteJid = "558591234567@s.whatsapp.net", fromMe = false) => ({ id, remoteJid, fromMe });

// ---------- webhook ----------
let r = bot.lerWebhookEvolution(webhook({ key: chave("A1"), messageType: "conversation", message: { conversation: " vaca 12 deu 10 " } }), INST);
ok(r.aceita && r.mensagem.tipo === "texto" && r.mensagem.texto === "vaca 12 deu 10" && r.mensagem.evolutionId === "A1", "texto simples");

r = bot.lerWebhookEvolution(webhook({ key: chave("A2"), messageType: "extendedTextMessage", message: { extendedTextMessage: { text: "respondendo" } } }), INST);
ok(r.aceita && r.mensagem.texto === "respondendo", "texto com citação (extendedTextMessage)");

r = bot.lerWebhookEvolution(webhook({ key: chave("A3"), messageType: "audioMessage", message: { audioMessage: { seconds: 5 } } }), INST);
ok(r.aceita && r.mensagem.tipo === "audio" && r.mensagem.texto === "", "áudio");

r = bot.lerWebhookEvolution(webhook({ key: chave("A4"), messageType: "imageMessage", message: { imageMessage: { caption: "nível 42 cm, 180 reais" } } }), INST);
ok(r.aceita && r.mensagem.tipo === "foto" && r.mensagem.texto === "nível 42 cm, 180 reais", "foto com legenda");

r = bot.lerWebhookEvolution(webhook({ key: chave("A5", "558591234567@s.whatsapp.net", true), messageType: "conversation", message: { conversation: "resposta do bot" } }), INST);
ok(!r.aceita, "mensagem enviada pelo próprio número é ignorada (senão a resposta vira laço)");

r = bot.lerWebhookEvolution(webhook({ key: chave("A6", "1203630@g.us"), messageType: "conversation", message: { conversation: "oi" } }), INST);
ok(!r.aceita, "grupo é ignorado");

r = bot.lerWebhookEvolution(webhook({ key: chave("A7"), messageType: "conversation", message: { conversation: "oi" } }, { instance: "Outra" }), INST);
ok(!r.aceita, "outra instância é ignorada");

r = bot.lerWebhookEvolution(webhook({ key: chave("A8"), messageType: "conversation", message: { conversation: "oi" } }, { event: "MESSAGES_UPSERT" }), INST);
ok(r.aceita, "evento em maiúsculas (MESSAGES_UPSERT) também vale");

r = bot.lerWebhookEvolution(webhook({ key: chave("A9"), messageType: "conversation", message: { conversation: "oi" } }, { event: "messages.update" }), INST);
ok(!r.aceita, "outro evento é ignorado");

r = bot.lerWebhookEvolution(webhook({ key: chave("A10"), messageType: "stickerMessage", message: { stickerMessage: {} } }), INST);
ok(!r.aceita, "figurinha (sem texto) é ignorada");

ok(!bot.lerWebhookEvolution(null, INST).aceita && !bot.lerWebhookEvolution("x", INST).aceita, "corpo inválido não quebra");

// ---------- telefone ----------
ok(bot.chaveTelefone("5585991234567@s.whatsapp.net") === "558591234567", "tira o nono dígito");
ok(bot.chaveTelefone("558591234567") === "558591234567", "sem o nono dígito fica igual");
ok(bot.chaveTelefone("(85) 99123-4567") === "558591234567", "com máscara e sem 55");
ok(bot.chaveTelefone("simulador:5585991234567") === "558591234567", "o prefixo do simulador não atrapalha");

// ---------- SIM/NÃO ----------
for (const t of ["sim", "SIM!", "Sim, pode apagar", "confirmo", "pode"]) ok(bot.interpretarConfirmacao(t) === "sim", `"${t}" confirma`);
for (const t of ["não", "nao", "NÃO apaga não", "pode não", "cancela"]) ok(bot.interpretarConfirmacao(t) === "nao", `"${t}" cancela`);
for (const t of ["vaca 12 deu 10", "simone", "possível"]) ok(bot.interpretarConfirmacao(t) === null, `"${t}" não é resposta`);

// ---------- lote ----------
let lote = bot.montarLote([
  { id: 1, tipo: "texto", texto: "vaca 12 deu 10", midia_path: null, foto_usada: false },
  { id: 2, tipo: "audio", texto: "a 15 deu 12", midia_path: null, foto_usada: false },
]);
ok(lote.texto === "vaca 12 deu 10\na 15 deu 12" && lote.responderEmAudio, "junta as mensagens; última em áudio → resposta em áudio");

lote = bot.montarLote([
  { id: 1, tipo: "audio", texto: null, midia_path: null, foto_usada: false },
  { id: 2, tipo: "texto", texto: "oi", midia_path: null, foto_usada: false },
]);
ok(lote.texto.startsWith(bot.AUDIO_NAO_ENTENDIDO) && !lote.responderEmAudio, "áudio sem transcrição avisa; última em texto → resposta em texto");

lote = bot.montarLote([{ id: 1, tipo: "foto", texto: "", midia_path: "p/1.jpg", foto_usada: false }]);
ok(lote.soFotoSemLegenda && lote.fotoDisponivel && lote.texto === "[foto]", "foto sem legenda");

lote = bot.montarLote([
  { id: 1, tipo: "foto", texto: "", midia_path: "p/1.jpg", foto_usada: true },
  { id: 2, tipo: "texto", texto: "nível 40, 150 reais", midia_path: null, foto_usada: false },
]);
ok(!lote.soFotoSemLegenda && !lote.fotoDisponivel, "foto já usada não vale de novo");


// ============================================================
// Agente (fase 3): ferramentas, intenção do log e o laço com um modelo falso
// ============================================================
const fer = await carregar("bot-ferramentas");
const ag = await carregar("bot-agente");
const regras = await carregar("bot-regras");

const nomes = fer.FERRAMENTAS.map((f) => f.nome);
ok(new Set(nomes).size === nomes.length, "nomes de ferramenta únicos");
ok(
  fer.FERRAMENTAS.every((f) => f.descricao && (f.parametros.required ?? []).every((r) => r in f.parametros.properties)),
  "toda ferramenta tem descrição e os obrigatórios existem nos parâmetros",
);
ok(nomes.includes("pedir_exclusao") && !nomes.some((n) => /^(excluir|apagar|deletar)/.test(n)), "não existe ferramenta que apague: só pedir_exclusao");

const vaca = (v) => JSON.stringify(fer.interpretarVaca(v));
ok(vaca("12") === '{"numero":12}' && vaca("vaca 12") === '{"numero":12}' && vaca("a 15") === '{"numero":15}' && vaca("nº 5") === '{"numero":5}', "número da vaca");
ok(vaca("Mimosa") === '{"nome":"Mimosa"}' && vaca("Meias Branca") === '{"nome":"Meias Branca"}', "nome da vaca");
ok(fer.interpretarVaca("") === null && fer.interpretarVaca(undefined) === null, "vaca vazia");

const ch = (...ns) => ns.map((n) => (typeof n === "string" ? { nome: n, args: {} } : n));
ok(fer.intencaoDasChamadas(ch("buscar_vaca", "registrar_leite")) === "registrar_leite", "intenção: o registro ganha da busca");
ok(fer.intencaoDasChamadas(ch("consultar_vaca", "registrar_parto")) === "registrar_parto", "intenção: o registro ganha da consulta");
ok(fer.intencaoDasChamadas(ch("listar_vacas")) === "consultar_relatorio", "intenção: lista é relatório");
ok(fer.intencaoDasChamadas(ch({ nome: "pedir_exclusao", args: { o_que: "financeiro" } })) === "deletar_financeiro", "intenção: apagar financeiro");
ok(fer.intencaoDasChamadas([]) === "outro", "sem ferramenta = outro (conversa)");

// modelo falso: devolve, a cada volta, o próximo item do roteiro
function modeloFalso(roteiro) {
  const vistos = [];
  const chamar = async (input) => {
    vistos.push(structuredClone(input));
    const passo = roteiro.shift();
    if (!passo) throw new Error("roteiro acabou");
    return { output: passo };
  };
  return { chamar, vistos };
}
const pedido = (name, args, call_id = `c-${name}`) => ({ type: "function_call", name, arguments: JSON.stringify(args), call_id });
const fala = (text) => ({ type: "message", content: [{ type: "output_text", text }] });

let executadas = [];
const executar = async (nome, args) => {
  executadas.push({ nome, args });
  if (nome === "quebra") throw new Error("banco fora");
  return JSON.stringify({ ok: true, mensagem: `feito ${nome}` });
};

let m = modeloFalso([
  [{ type: "reasoning", id: "r1" }, pedido("registrar_parto", { vaca: "Mimosa", data: "2026-12-07" }), pedido("registrar_leite", { lancamentos: [{ vaca: "12", litros: 10 }] })],
  [fala("**Pronto!** Parto da Mimosa e leite da 12 registrados.")],
]);
r = await ag.rodarAgente({
  contexto: "ctx",
  historico: [{ direcao: "entrada", texto: "oi" }, { direcao: "saida", texto: "olá" }],
  mensagem: "a Mimosa pariu ontem e a 12 deu 10",
  chamarModelo: m.chamar,
  executar,
});
ok(r.texto === "*Pronto!* Parto da Mimosa e leite da 12 registrados." && r.motivo === "fim", "laço: executa e responde; negrito do WhatsApp");
ok(r.chamadas.length === 2 && executadas.map((e) => e.nome).join() === "registrar_parto,registrar_leite", "laço: duas ações na mesma mensagem");
const segunda = m.vistos[1];
ok(
  segunda[0].role === "developer" && segunda[1].role === "user" && segunda[2].role === "assistant" && segunda[3].content.includes("Mimosa"),
  "laço: contexto, histórico e a mensagem na ordem",
);
ok(
  segunda.some((i) => i.type === "reasoning") &&
    segunda.filter((i) => i.type === "function_call_output").map((i) => i.call_id).join() === "c-registrar_parto,c-registrar_leite",
  "laço: devolve o raciocínio e o resultado de cada ferramenta com o call_id",
);

executadas = [];
m = modeloFalso([[{ type: "function_call", name: "registrar_leite", arguments: "{quebrado", call_id: "x" }, pedido("quebra", {})], [fala("ok")]]);
r = await ag.rodarAgente({ contexto: "", historico: [], mensagem: "x", chamarModelo: m.chamar, executar });
ok(
  r.chamadas[0].resultado.startsWith("Erro:") && r.chamadas[1].resultado === "Erro: banco fora" && executadas.length === 1,
  "laço: argumento inválido e ferramenta que falha voltam como erro pro modelo, sem derrubar",
);

m = modeloFalso(Array.from({ length: 10 }, (_, i) => [pedido("buscar_vaca", { texto: "x" }, `b${i}`)]));
r = await ag.rodarAgente({ contexto: "", historico: [], mensagem: "x", chamarModelo: m.chamar, executar, maxVoltas: 3 });
ok(r.texto === null && r.motivo === "voltas demais" && r.chamadas.length === 3, "laço: para depois do máximo de voltas");

// a IA cai no meio: quem chama ainda sabe o que foi executado
const anotadas = [];
m = modeloFalso([[pedido("registrar_financeiro", { tipo: "despesa", valor: 50, categoria: "racao" })]]);
let caiu = false;
try {
  await ag.rodarAgente({ contexto: "", historico: [], mensagem: "x", chamarModelo: m.chamar, executar, chamadas: anotadas });
} catch {
  caiu = true;
}
ok(caiu && anotadas.length === 1 && anotadas[0].nome === "registrar_financeiro", "laço: se a IA cair, as chamadas feitas ficam anotadas (sem repetir o registro)");

ok(
  ag.resumoDasChamadas(
    [
      { nome: "buscar_vaca", args: {}, resultado: '{"ok":true}' },
      { nome: "registrar_leite", args: {}, resultado: '{"ok":true,"mensagem":"Registrado 10 L da vaca 12."}' },
      { nome: "registrar_parto", args: {}, resultado: "Erro: x" },
    ],
    new Set(["buscar_vaca"]),
  ) === "Registrado 10 L da vaca 12.",
  "resumo das ações quando o modelo não responde",
);
ok(ag.limparResposta("# Título\n\n\n\n**a** e __b__") === "Título\n\n*a* e _b_", "limpa markdown");

// perguntas do gestor (0076): acabamento próprio, sem o corte de 3000 letras do WhatsApp
{
  const longo = "**x** " + "a".repeat(5000);
  const mf = modeloFalso([[fala(longo)]]);
  const rf = await ag.rodarAgente({ contexto: "c", historico: [], mensagem: "p", chamarModelo: mf.chamar, executar, formatar: (t) => t.trim() });
  ok(rf.texto === longo.trim(), "formatar: resposta do painel inteira, sem virar formato do WhatsApp");
}

const ctx = regras.contextoDaConversa({ hoje: "2026-12-08", fazenda: "Fazenda Sousa", produtor: "Zé", respostaFalada: true, fotoDisponivel: false });
ok(ctx.includes("08/12/2026") && ctx.includes("Fazenda Sousa") && ctx.includes("FALADA"), "contexto: data, fazenda e aviso de resposta falada");
ok(!regras.contextoDaConversa({ hoje: "2026-12-08", fazenda: null, produtor: null, respostaFalada: false, fotoDisponivel: true }).includes("FALADA"), "contexto: texto não pede resposta falada");


// relatório pronto vai direto, sem a 2ª volta do modelo (08/12/2026: ~10 s a menos)
const pronto = (nome, resultado) => {
  if (nome !== "relatorio") return null;
  const r = JSON.parse(resultado);
  return r.ok !== false && r.mensagem ? r.mensagem : null;
};
const execRel = async (nome) =>
  nome === "relatorio" ? JSON.stringify({ ok: true, mensagem: "**Reprodução do rebanho**\n- vaca 1" }) : JSON.stringify({ ok: false, mensagem: "não achei" });
m = modeloFalso([[pedido("relatorio", { tipo: "reproducao" })]]);
r = await ag.rodarAgente({ contexto: "", historico: [], mensagem: "relatório reprodutivo", chamarModelo: m.chamar, executar: execRel, passarDireto: pronto });
ok(r.motivo === "direto" && r.texto === "*Reprodução do rebanho*\n- vaca 1" && m.vistos.length === 1, "relatório pronto: uma volta só, texto do banco direto");

m = modeloFalso([[pedido("relatorio", { tipo: "reproducao" }), pedido("registrar_leite", {}, "c2")], [fala("feito os dois")]]);
r = await ag.rodarAgente({ contexto: "", historico: [], mensagem: "x", chamarModelo: m.chamar, executar: execRel, passarDireto: pronto });
ok(r.motivo === "fim" && r.texto === "feito os dois" && m.vistos.length === 2, "duas ações na mesma volta: o modelo escreve a resposta");

m = modeloFalso([[pedido("consultar_vaca", { vaca: "Mimoza" })], [fala("Você quis dizer a Mimosa?")]]);
r = await ag.rodarAgente({ contexto: "", historico: [], mensagem: "x", chamarModelo: m.chamar, executar: execRel, passarDireto: pronto });
ok(r.motivo === "fim" && m.vistos.length === 2, "consulta que falhou volta pro modelo (ele pergunta)");


// resposta antiga longa entra cortada no histórico: sem ela inteira, o modelo consulta de novo
const longa = "*Reprodução do rebanho*\nPrevisão de parto (12):\n" + Array.from({ length: 30 }, (_, i) => `- vaca ${i} — parto em 03/02/2027`).join("\n");
const curta = ag.encurtarResposta(longa);
ok(curta.endsWith(ag.MARCA_OMITIDA) && curta.length < 300 && curta.startsWith("*Reprodução do rebanho*"), "resposta longa: só o começo + a marca");
ok(ag.encurtarResposta("Registrado 10 L da vaca 1.") === "Registrado 10 L da vaca 1.", "resposta curta fica inteira");
m = modeloFalso([[fala("ok")]]);
await ag.rodarAgente({
  contexto: "",
  historico: [{ direcao: "entrada", texto: longa }, { direcao: "saida", texto: longa }],
  mensagem: "relatório reprodutivo",
  chamarModelo: m.chamar,
  executar,
});
ok(m.vistos[0][1].content === longa && m.vistos[0][2].content.endsWith(ag.MARCA_OMITIDA), "só a resposta do bot é cortada; a mensagem do produtor fica inteira");

terminar("bot.test.mjs");
