import "server-only";
import { createServiceClient } from "./supabase/service";
import { atenderConversa, atendenteEco, type Atendente, type Conversa } from "./bot-atendimento";
import { atendenteAgente } from "./bot-agente-openai";

// Worker da fila do WhatsApp (0075), dentro do próprio servidor do site (instrumentation.ts).
// Acorda quando chega mensagem (acordarFila, chamado pelo webhook e pelo simulador) e, por
// garantia, a cada POLL_MS — pega conversa que ficou pra trás num reinício ou que voltou pra
// fila depois de erro. Até 3 conversas ao mesmo tempo; o banco (skip locked) nunca entrega a
// mesma conversa duas vezes, nem com duas instâncias do site.
//
// O estado fica em globalThis: o Next empacota instrumentation.ts e as rotas separadamente, e
// cada pacote teria a própria cópia deste módulo.

const POLL_MS = 10_000;
const SIMULTANEAS = 3;

type Estado = {
  rodando: boolean;
  deNovo: boolean;
  ultimoErro?: string;
  acordar?: ReturnType<typeof setTimeout>;
  poll?: ReturnType<typeof setInterval>;
};
const global = globalThis as typeof globalThis & { __gestaopecBotFila?: Estado };
const estado: Estado = (global.__gestaopecBotFila ??= { rodando: false, deNovo: false });

// o agente precisa da chave da OpenAI; sem ela (ou com BOT_ATENDENTE=eco), o eco serve pra testar a fila
const atendente: Atendente = (pedido) =>
  process.env.OPENAI_API_KEY && process.env.BOT_ATENDENTE !== "eco" ? atendenteAgente(pedido) : atendenteEco(pedido);

async function pegar(): Promise<Conversa | null> {
  const { data, error } = await createServiceClient().rpc("bot_pegar_conversa", { p_trava_segundos: 180 });
  if (error) throw new Error(`bot_pegar_conversa: ${error.message}`);
  return data && data.telefone ? (data as Conversa) : null;
}

async function trabalhar() {
  for (;;) {
    const conversa = await pegar();
    if (!conversa) return;
    await atenderConversa(conversa, atendente);
  }
}

export async function processarFila() {
  if (estado.rodando) {
    estado.deNovo = true;
    return;
  }
  estado.rodando = true;
  try {
    do {
      estado.deNovo = false;
      await Promise.all(Array.from({ length: SIMULTANEAS }, trabalhar));
    } while (estado.deNovo);
    estado.ultimoErro = undefined;
  } catch (e) {
    // o mesmo erro a cada volta (ex.: 0075 ainda não aplicada) aparece uma vez só no log
    const msg = e instanceof Error ? e.message : String(e);
    if (msg !== estado.ultimoErro) console.error("[bot] fila", msg);
    estado.ultimoErro = msg;
  } finally {
    estado.rodando = false;
  }
}

/** Processa a fila daqui a `ms` (o tempo de espera da mensagem que acabou de chegar). */
export function acordarFila(ms: number) {
  if (estado.acordar) clearTimeout(estado.acordar);
  estado.acordar = setTimeout(() => {
    estado.acordar = undefined;
    void processarFila();
  }, ms);
}

export function iniciarFila() {
  if (estado.poll) return;
  estado.poll = setInterval(() => void processarFila(), POLL_MS);
  void processarFila();
  console.log("[bot] fila do WhatsApp ligada");
}
