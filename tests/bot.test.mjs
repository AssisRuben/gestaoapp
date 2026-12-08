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

terminar("bot.test.mjs");
