import { exigirGestor } from "@/lib/propriedade";
import { hojeBrasil } from "@/lib/datas";
import { AgenteAbas } from "../agente-abas";
import { ConversasClient } from "./conversas-client";
import { listarConversas } from "./actions";

// Conversas do agente do WhatsApp, com intervenção do gestor (0076). A lista e a conversa aberta
// se atualizam sozinhas (o cliente relê a cada poucos segundos).
export default async function ConversasPage() {
  await exigirGestor();
  const { conversas, error } = await listarConversas();
  return (
    <>
      <AgenteAbas />
      <ConversasClient iniciais={conversas} erroInicial={error ?? null} hoje={hojeBrasil()} />
    </>
  );
}
