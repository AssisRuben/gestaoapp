import { exigirGestor } from "@/lib/propriedade";
import { AgenteAbas } from "../agente-abas";
import { PerguntasClient } from "./perguntas-client";

// Perguntas do gestor ao banco: a IA do site consulta só em leitura (0076, src/lib/gestor-perguntas.ts).
export default async function PerguntasPage() {
  await exigirGestor();
  return (
    <>
      <AgenteAbas />
      <PerguntasClient iaConfigurada={!!process.env.OPENAI_API_KEY} />
    </>
  );
}
