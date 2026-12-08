import { exigirGestor } from "@/lib/propriedade";
import { createServiceClient } from "@/lib/supabase/service";
import { SimuladorClient, type NumeroSimulavel } from "./simulador-client";

// Conversa de teste com o atendimento do WhatsApp no site, sem celular (0075, fase 2 de
// deploy/PLANO_AGENTE_SITE.md). Lista os números ativos de cada fazenda.
export default async function SimuladorPage() {
  await exigirGestor();
  const { data } = await createServiceClient()
    .from("usuarios_whatsapp")
    .select("telefone, propriedades(nome_propriedade)")
    .eq("ativo", true)
    .order("telefone");

  const numeros: NumeroSimulavel[] = (data ?? [])
    .map((u) => {
      const p = u.propriedades as { nome_propriedade?: string } | { nome_propriedade?: string }[] | null;
      const nome = (Array.isArray(p) ? p[0] : p)?.nome_propriedade ?? "Fazenda sem nome";
      return { telefone: u.telefone as string, fazenda: nome };
    })
    .sort((a, b) => a.fazenda.localeCompare(b.fazenda, "pt-BR"));

  return <SimuladorClient numeros={numeros} />;
}
