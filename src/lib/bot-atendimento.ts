import "server-only";
import { createServiceClient } from "./supabase/service";
import { baixarMidia, enviarAudio, enviarTexto } from "./bot-whatsapp";
import { falar, transcrever } from "./bot-audio";
import {
  AUDIO_NAO_ENTENDIDO,
  ehSimulador,
  interpretarConfirmacao,
  montarLote,
  type Lote,
  type MensagemDoLote,
} from "./bot-mensagens";

// Atende uma conversa pega da fila (bot_pegar_conversa, 0075): prepara áudio e foto, trata o
// SIM/NÃO de exclusão e a foto sem legenda sem gastar IA, confere o limite diário, pede a resposta
// ao atendente, envia, grava a resposta e o log, e devolve a conversa pra fila em caso de erro.
// O atendente (a IA) é trocável: a fase 2 usa um eco; a fase 3 liga o agente com ferramentas.

export type Conversa = {
  telefone: string;
  propriedade_id: string | null;
  remote_jid: string;
  trava: string;
  tentativas: number;
};

export type PedidoAtendente = {
  telefone: string;
  propriedadeId: string | null;
  lote: Lote;
  /** últimas mensagens da conversa (48 h), da mais antiga pra mais recente, sem o lote */
  historico: { direcao: "entrada" | "saida"; texto: string }[];
};

export type RespostaAtendente = { texto: string; intencao: string; entidades?: unknown };
export type Atendente = (pedido: PedidoAtendente) => Promise<RespostaAtendente>;

const MAX_TENTATIVAS = 3;
const PEDIR_DADOS_FOTO =
  'Recebi a foto. Agora me diga, por texto ou áudio, o nível na régua e o valor pago. Por exemplo: "abasteci o botijão, nível 42 cm, 180 reais". A foto vale por 15 minutos.';
const MENSAGEM_ERRO =
  "Desculpe, tive um problema no sistema ao processar sua mensagem e ela pode não ter sido registrada. Confira e, se precisar, mande de novo daqui a pouco.";

type Db = ReturnType<typeof createServiceClient>;

async function prepararMidias(db: Db, conversa: Conversa) {
  const { data } = await db
    .from("bot_mensagens")
    .select("id, tipo, evolution_id")
    .eq("telefone", conversa.telefone)
    .eq("direcao", "entrada")
    .eq("midia_pendente", true)
    .order("id");
  for (const m of data ?? []) {
    const atualizar: Record<string, unknown> = { midia_pendente: false };
    try {
      if (ehSimulador(conversa.remote_jid) || !m.evolution_id) {
        // o simulador só manda texto; nada a baixar
      } else if (m.tipo === "audio") {
        const midia = await baixarMidia(m.evolution_id);
        atualizar.texto = (await transcrever(midia.base64, midia.mimetype)) || AUDIO_NAO_ENTENDIDO;
      } else if (m.tipo === "foto" && conversa.propriedade_id) {
        const midia = await baixarMidia(m.evolution_id);
        const tipo = (midia.mimetype.split(";")[0].trim() || "image/jpeg").toLowerCase();
        const ext = tipo === "image/png" ? "png" : tipo === "image/webp" ? "webp" : "jpg";
        const caminho = `${conversa.propriedade_id}/${Date.now()}-${Math.random().toString(36).slice(2, 10)}.${ext}`;
        const { error } = await db.storage
          .from("botijao")
          .upload(caminho, Buffer.from(midia.base64, "base64"), { contentType: tipo });
        if (error) throw new Error(`Storage: ${error.message}`);
        atualizar.midia_path = caminho;
      }
    } catch (e) {
      // mídia que não deu pra pegar não trava a conversa: o áudio vira "não deu pra entender"
      console.error("[bot] mídia", m.id, e);
      if (m.tipo === "audio") atualizar.texto = AUDIO_NAO_ENTENDIDO;
    }
    await db.from("bot_mensagens").update(atualizar).eq("id", m.id);
  }
}

async function lerConversa(db: Db, telefone: string) {
  const desde = new Date(Date.now() - 48 * 3_600_000).toISOString();
  const { data, error } = await db
    .from("bot_mensagens")
    .select("id, direcao, tipo, texto, midia_path, foto_usada")
    .eq("telefone", telefone)
    .gte("created_at", desde)
    .order("id", { ascending: false })
    .limit(40);
  if (error) throw new Error(`bot_mensagens: ${error.message}`);
  const linhas = (data ?? []).reverse();
  const ultimaSaida = linhas.findLastIndex((l) => l.direcao === "saida");
  const lote = linhas.slice(ultimaSaida + 1) as MensagemDoLote[];
  const historico = linhas
    .slice(0, ultimaSaida + 1)
    .filter((l) => (l.texto ?? "").trim())
    .map((l) => ({ direcao: l.direcao as "entrada" | "saida", texto: l.texto as string }));
  return { lote, historico };
}

async function responder(
  db: Db,
  conversa: Conversa,
  lote: Lote,
  resposta: RespostaAtendente,
) {
  let evolutionId: string | null = null;
  let tipo: "texto" | "audio" = "texto";
  let naoEnviada = false;
  if (lote.responderEmAudio && !ehSimulador(conversa.remote_jid)) {
    try {
      evolutionId = await enviarAudio(conversa.remote_jid, await falar(resposta.texto));
      tipo = "audio";
    } catch (e) {
      console.error("[bot] resposta em áudio falhou, vai por texto", e);
    }
  }
  if (tipo === "texto") {
    // duas tentativas. Se o WhatsApp não aceitar, a resposta fica gravada e a conversa encerra: a
    // fila NÃO pode repetir o atendimento, que já pode ter registrado leite, parto, despesa...
    for (let tentativa = 1; ; tentativa++) {
      try {
        evolutionId = await enviarTexto(conversa.remote_jid, resposta.texto);
        break;
      } catch (e) {
        console.error(`[bot] envio falhou (tentativa ${tentativa})`, e);
        if (tentativa >= 2) {
          naoEnviada = true;
          break;
        }
        await new Promise((ok) => setTimeout(ok, 3000));
      }
    }
  }

  await db.from("bot_mensagens").insert({
    telefone: conversa.telefone,
    propriedade_id: conversa.propriedade_id,
    direcao: "saida",
    tipo,
    texto: resposta.texto,
    evolution_id: evolutionId,
  });
  await db.from("interacoes_log").insert({
    propriedade_id: conversa.propriedade_id,
    intencao_detectada: resposta.intencao,
    entidades_extraidas: naoEnviada
      ? { nao_enviada: true, detalhe: resposta.entidades ?? null }
      : (resposta.entidades ?? null),
    mensagem_recebida: (ehSimulador(conversa.remote_jid) ? "[simulador] " : "") + lote.texto,
    resposta_enviada: resposta.texto,
  });
}

async function concluir(db: Db, conversa: Conversa, adiarSegundos: number | null = null) {
  const { error } = await db.rpc("bot_concluir_conversa", {
    p_telefone: conversa.telefone,
    p_trava: conversa.trava,
    p_adiar_segundos: adiarSegundos,
  });
  if (error) console.error("[bot] concluir", conversa.telefone, error.message);
}

export async function atenderConversa(conversa: Conversa, atendente: Atendente) {
  const db = createServiceClient();
  let lote: Lote | null = null;
  try {
    await prepararMidias(db, conversa);
    const { lote: mensagens, historico } = await lerConversa(db, conversa.telefone);
    if (!mensagens.length) return await concluir(db, conversa);
    lote = montarLote(mensagens);

    // SIM/NÃO de uma exclusão pendente: o código decide, a IA nunca apaga (regra 6). Qualquer
    // outra resposta cancela a pendência e segue pro atendente.
    const confirmacao = interpretarConfirmacao(lote.texto);
    const { data: exclusao, error: erroExclusao } = await db.rpc("bot_confirmar_exclusao", {
      p_telefone: conversa.telefone,
      p_confirma: confirmacao === "sim",
    });
    if (erroExclusao) throw new Error(`bot_confirmar_exclusao: ${erroExclusao.message}`);
    if (exclusao?.pendente && confirmacao !== null) {
      await responder(db, conversa, lote, { texto: exclusao.mensagem, intencao: "confirmacao_exclusao" });
      return await concluir(db, conversa);
    }

    if (lote.soFotoSemLegenda) {
      await responder(db, conversa, lote, { texto: PEDIR_DADOS_FOTO, intencao: "foto_sem_legenda" });
      return await concluir(db, conversa);
    }

    // limite diário (0059): conta uma vez por lote, não a cada nova tentativa depois de erro
    if (conversa.tentativas === 1) {
      const { data: limite, error } = await db.rpc("bot_consumir_interacao", { p_telefone: conversa.telefone });
      if (error) console.error("[bot] limite", error.message); // falha no banco não trava o atendimento
      else if (limite?.ok === false) {
        if (limite.avisar) await responder(db, conversa, lote, { texto: limite.mensagem, intencao: "limite_diario" });
        else {
          // silêncio: uma saída sem texto marca o lote como encerrado — senão essas mensagens entram
          // no próximo atendimento (ex.: no dia seguinte, junto com a mensagem nova). Saída sem texto
          // não aparece no histórico nem no simulador.
          await db.from("bot_mensagens").insert({
            telefone: conversa.telefone,
            propriedade_id: conversa.propriedade_id,
            direcao: "saida",
            tipo: "texto",
            texto: null,
          });
        }
        return await concluir(db, conversa);
      }
    }

    const resposta = await atendente({
      telefone: conversa.telefone,
      propriedadeId: conversa.propriedade_id,
      lote,
      historico,
    });
    await responder(db, conversa, lote, resposta);
    await concluir(db, conversa);
  } catch (e) {
    console.error("[bot] atendimento", conversa.telefone, e);
    if (conversa.tentativas < MAX_TENTATIVAS) return await concluir(db, conversa, 15 * conversa.tentativas);
    try {
      await responder(db, conversa, lote ?? montarLote([]), {
        texto: MENSAGEM_ERRO,
        intencao: "erro",
        entidades: { detalhe: e instanceof Error ? e.message.slice(0, 500) : String(e) },
      });
    } catch (e2) {
      console.error("[bot] nem o aviso de erro saiu", e2);
    }
    await concluir(db, conversa);
  }
}

/** Repete a mensagem, sem IA: serve pra testar a fila, o áudio e a foto. */
export const atendenteEco: Atendente = async ({ lote }) => ({
  texto: `Recebi: ${lote.texto || "(sem texto)"}\n\n(Teste do atendimento no site, sem IA: falta a OPENAI_API_KEY ou BOT_ATENDENTE=eco.)`,
  intencao: "eco",
});
