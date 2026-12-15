# Fazenda Leite — contexto do projeto

## Visão geral

Sistema de gestão de fazenda leiteira (metodologia PAEZ/Balde Cheio). Já existe um bot de WhatsApp
(n8n + Evolution API + Supabase) em produção que os produtores usam pra registrar leite, partos,
coberturas, diagnósticos de prenhez e lançamentos financeiros. Este projeto novo é um **site** que
compartilha o mesmo banco Supabase — pra clientes acessarem direto, e pra gerar relatórios mais
sofisticados durante visitas técnicas (veterinário/zootecnista).

**Importante**: o bot de WhatsApp continua em produção e continuará escrevendo nesse mesmo banco.
O site não substitui o bot, coexiste com ele. Qualquer regra de negócio nova deve, idealmente,
ficar no banco (função RPC/trigger), não duplicada em JS do site, porque o bot **não vai chamar**
código do site.

## Stack recomendada pro site

- Next.js (App Router, TypeScript)
- Supabase Auth (login) + Row Level Security (autorização, chave de tenant = `propriedade_id`)
- Regras de escrita com invariantes de negócio → funções RPC no Postgres, chamadas tanto pelo
  site quanto (no futuro) pelo bot, para não duplicar lógica em dois lugares.

## Schema do banco (Supabase/Postgres)

Todos os `id` são `uuid` com `gen_random_uuid()`. Única coluna UNIQUE além das PKs:
`usuarios_whatsapp.telefone`.

```
propriedades (tabela raiz/tenant)
  id uuid PK
  nome_propriedade text NOT NULL
  nome_produtor text NOT NULL
  municipio text
  estado text
  tecnico_responsavel text
  created_at, updated_at timestamptz

vacas
  id uuid PK
  propriedade_id uuid NOT NULL -> propriedades.id
  mae_id uuid -> vacas.id (auto-referência)
  status_produtivo text        -- valores reais observados: "novilha" | "lactacao" | "seca"
  status_reprodutivo text      -- valores reais observados: "vazia" | "prenhe" | "vazia_em_servico"
  data_parto date
  numero_identificacao integer -- chave natural usada em TODO o resto do sistema
  created_at, updated_at timestamptz

coberturas
  id uuid PK
  vaca_id uuid NOT NULL -> vacas.id
  data_cobertura date NOT NULL
  diagnostico_prenhez text default 'pendente'  -- valores: 'pendente' | 'positivo' | 'negativo'
  created_at timestamptz
  -- GAP DE SCHEMA: não tem coluna pra touro/sêmen usado. Se precisar rastrear, adicionar coluna.

partos
  id uuid PK
  vaca_id uuid NOT NULL -> vacas.id
  cobertura_id uuid -> coberturas.id (a cobertura que resultou nesse parto, se rastreada)
  data_parto date NOT NULL
  producao_total numeric
  projecao_305 numeric   -- NÃO confiar no valor gravado aqui, ver "Cálculos" abaixo
  persistencia numeric    -- idem
  dias_em_aberto integer  -- idem
  iep integer             -- este É calculado corretamente no INSERT (ver abaixo)
  created_at timestamptz
  ativa boolean NOT NULL default true  -- só UM parto "ativo" (lactação corrente) por vaca

bezerros
  id uuid PK
  propriedade_id uuid NOT NULL -> propriedades.id
  parto_id uuid -> partos.id
  mae_id uuid -> vacas.id
  vaca_id_gerada uuid -> vacas.id   -- null até o bezerro ser cadastrado como vaca adulta
  numero_identificacao integer     -- preenchido no momento do registro do parto (bezerros
                                     -- antigos, cadastrados antes dessa mudança, podem estar com
                                     -- este campo null — ver regra 4)
  sexo text                        -- CHECK: 'macho' | 'femea' | 'natimorto'
  data_nascimento date
  created_at timestamptz

controle_leite
  id uuid PK
  vaca_id uuid NOT NULL -> vacas.id
  parto_id uuid NOT NULL -> partos.id   -- OBRIGATÓRIO: só dá pra lançar leite se a vaca tiver
                                          -- um parto com ativa=true
  litros numeric NOT NULL
  data_controle date NOT NULL
  created_at timestamptz
  periodo text   -- opcional: 'manha' | 'tarde' | 'dia_inteiro'. Recriada em 0025 (não existia
                 -- desde 0016). Serve pra saber qual ordenha corrigir/apagar quando há mais de uma
                 -- no dia. Não vai pro controle_leite_historico ao arquivar a lactação.

financeiro
  id uuid PK
  propriedade_id uuid NOT NULL -> propriedades.id
  tipo text NOT NULL           -- CHECK: apenas 'despesa' ou 'receita'
  categoria text                -- livre, mas o bot normaliza pra minúsculo sem acento
  valor numeric NOT NULL
  data date NOT NULL
  created_at timestamptz
  -- índice: idx_financeiro_propriedade_data (propriedade_id, data)

patrimonio
  id uuid PK
  propriedade_id uuid NOT NULL -> propriedades.id
  tipo_ativo text
  valor_total numeric
  taxa_juros numeric
  vida_util integer
  created_at timestamptz
  -- ainda NÃO integrado ao bot. Fora de escopo do módulo financeiro atual.

usuarios_whatsapp
  id uuid PK
  propriedade_id uuid NOT NULL -> propriedades.id
  telefone text NOT NULL UNIQUE
  papel text NOT NULL default 'produtor'
  ativo boolean NOT NULL default true
  created_at timestamptz

interacoes_log
  id uuid PK
  propriedade_id uuid -> propriedades.id
  intencao_detectada text
  entidades_extraidas jsonb
  mensagem_recebida text
  resposta_enviada text
  created_at timestamptz
```

## Regras de negócio / invariantes (aprendidas com bugs reais no bot)

Estas regras hoje vivem em JavaScript espalhado nos Code nodes do n8n. Ao construir o site,
o ideal é portar isso pra funções RPC no Postgres — assim bot e site chamam a mesma lógica.

1. **Registrar parto** deve, na mesma transação lógica:
   - Fechar a lactação anterior: `UPDATE partos SET ativa=false WHERE vaca_id=X AND ativa=true`
   - Calcular `iep` = dias entre a data do novo parto e a `data_parto` do parto anterior ativo
     (null se for o primeiro parto da vaca)
   - Vincular a cobertura confirmada mais recente (`diagnostico_prenhez='positivo'`) como
     `cobertura_id` do novo parto, se existir
   - Atualizar a vaca: `status_produtivo='lactacao'`, `status_reprodutivo='vazia'` (ela precisa
     ser coberta de novo — **não** usar "lactante", esse valor não existe no vocabulário real)
   - Criar um registro em `bezerros` (mae_id = vaca, parto_id = novo parto), já preenchendo
     `numero_identificacao`, `sexo` e `data_nascimento` — esses três campos são capturados neste
     momento, não depois (ver regra 4 pra como isso é usado no cadastro da vaca gerada por esse
     bezerro)

2. **Registrar leite** exige que a vaca tenha um parto com `ativa=true`. Sem isso, o insert
   falha (`parto_id` é `NOT NULL`). Sempre checar e responder algo instrutivo antes de tentar
   inserir, não deixar estourar erro de constraint.

3. **Diagnóstico de prenhez** (`coberturas.diagnostico_prenhez`) *deveria* atualizar só a cobertura
   **mais recente** da vaca — isso é a intenção (permitindo tanto confirmar `pendente` →
   `positivo`/`negativo` quanto corrigir um diagnóstico já registrado errado, inclusive voltar
   pra `pendente`). **Mas o bot hoje não implementa isso com precisão**: o UPDATE filtra só por
   `vaca_id` (sem `ORDER BY data_cobertura DESC LIMIT 1` nem filtro por `id` de cobertura
   específica), então se a vaca tiver mais de uma cobertura na tabela, **todas** são atualizadas
   pelo mesmo UPDATE. Ao portar essa regra pro site/RPC, implementar corretamente com
   `ORDER BY data_cobertura DESC LIMIT 1` (ou UPDATE só pelo `id` da cobertura certa) — não repetir
   o bug do bot.

4. **Cadastro de vaca nova**: se não vier número, usar `MAX(numero_identificacao) + 1` da
   propriedade. Sempre checar duplicata antes de inserir (número já pode existir). Se a vaca
   tiver mãe informada (`numero_mae`), o vínculo com o bezerro correspondente deve ser feito em
   duas etapas, nesta ordem:
   1. Tentar achar por número: `bezerros.numero_identificacao = <número da vaca sendo cadastrada>
      AND bezerros.mae_id = <mãe>`. Esse é o caminho esperado agora que `numero_identificacao` de
      `bezerros` é preenchido no registro do parto (ver schema acima).
   2. Só se não encontrar nada por número, cair no fallback antigo: pegar o bezerro **sem**
      `vaca_id_gerada` mais recente dessa mãe (`ORDER BY created_at DESC LIMIT 1`). Esse fallback
      existe pra cobrir bezerros antigos, cadastrados antes dessa mudança, que ficaram sem
      número.

   **Nota de implementação**: a função `cadastrar_vaca` já implementa as duas etapas corretamente
   (`supabase/migrations/0003_cadastrar_vaca_busca_bezerro_por_numero.sql` substituiu a versão
   original em `0002_cadastrar_vaca.sql`, que só fazia a etapa 2).

5. **Cálculos que NÃO devem ser lidos direto do banco** — `partos.dias_em_aberto`,
   `partos.persistencia`, `partos.projecao_305` ficam desatualizados assim que o tempo passa ou
   chega leite novo. O bot calcula isso **ao vivo**, toda vez que gera um relatório, em vez de
   confiar no valor gravado:
   - `dias_em_aberto` = se já tem cobertura pós-parto com diagnóstico positivo, é
     `data_cobertura - data_parto`; senão, é `hoje - data_parto` (continua contando)
   - `projecao_305` = `(litros acumulados na lactação / dias em lactação) × 305`
   - `persistencia` = `(média diária dos últimos 30 dias / média diária dos 30 dias anteriores) × 100`,
     só calculável com pelo menos 60 dias de lactação
   - `iep`, esse sim, é gravado corretamente no momento do parto (ver regra 1) e pode ser lido
     direto do banco.
   - **Regra atual, site e bot** (`src/lib/indicadores.ts` e `_indicadores_lactacao`, 0027): a
     média diária é a média dos DIAS PESADOS (soma das ordenhas do dia ÷ nº de dias com pesagem),
     e projeção 305 e persistência usam essa média. A conta antiga do bot (acumulado ÷ dias em
     lactação) subestimava com controle leiteiro semanal/mensal. Dias em aberto vão até a
     cobertura positiva MAIS RECENTE da lactação.

6. **Deletar qualquer coisa** (registro de leite, lançamento financeiro) deve pedir confirmação
   antes de executar — nunca apagar direto na primeira mensagem/ação. **O bot atual viola essa
   própria regra pro leite, ver BUG #1 abaixo** — o módulo financeiro implementa certo (delete só
   roda depois do usuário responder SIM, via uma pendência salva no Redis com TTL de 300s); use o
   financeiro como referência de implementação correta, não o de leite.

7. **Constantes do ciclo reprodutivo** usadas nos cálculos ao vivo (relatórios), não achadas no
   schema mas fixas no código do bot:
   - Gestação assumida = **283 dias** → `data_parto_previsto = data_cobertura + 283 dias`
     (a partir da cobertura com `diagnostico_prenhez='positivo'`)
   - Secagem prevista = **60 dias antes** do parto previsto
   - Janela de "vacas para secar" nos relatórios gerais = entre 5 dias atrás e 30 dias à frente
     da data de secagem prevista

8. **Módulo financeiro** — regras de negócio (hoje só existem no prompt da IA do bot, sem
   enforcement em SQL/JS; considerar mover pra RPC/constraint se o site for a fonte de verdade):
   - `registrar_financeiro`: se a categoria não vier na mensagem, a IA **infere** uma categoria
     curta e padronizada. Lista de categorias em uso (site e bot, definida em
     `src/app/(app)/financeiro/financeiro-client.tsx`, 2026-09-06): despesa — "ração",
     "medicação", "veterinário", "combustível", "energia elétrica", "mão de obra", "manutenção",
     "produtos da ordenha", "inseminação artificial", "custo com pastagem", "outros"; receita —
     "venda de leite", "venda de animal", "outros". "veterinário" cobre só visita/consulta;
     remédio/vacina/vermífugo vai em "medicação". Categoria vazia grava como `'outros'`.
     Normalização pra minúsculo/sem acento é feita só pela IA no prompt — **não há garantia no
     banco** de que os dados estejam limpos.
   - `consultar_financeiro`: período default (sem `periodo_dias` explícito e sem "hoje" na
     mensagem) é **mês atual + mês passado**. Calcula total de despesas, receitas e saldo, e
     agrupa por `"tipo - categoria"`.
   - `atualizar_financeiro`: localiza o lançamento alvo por `categoria` (case-insensitive) +
     `tipo` + `data` (todos os critérios opcionais), pega o mais recente que bate
     (`ORDER BY created_at DESC`), e **atualiza direto, sem pedir confirmação** (diferente do
     delete).
   - `deletar_financeiro`: mesma lógica de seleção do alvo, mas exige confirmação SIM/NAO antes
     de executar (comportamento correto, ver regra 6).

## Constraints conhecidas no banco

```sql
-- financeiro.tipo só aceita esses dois valores
CHECK (tipo = ANY (ARRAY['receita'::text, 'despesa'::text]))

-- bezerros.sexo só aceita esses três valores
CHECK (sexo = ANY (ARRAY['macho'::text, 'femea'::text, 'natimorto'::text]))
```

## Bugs conhecidos no bot de WhatsApp (achados lendo o workflow n8n em 2026-07-16)

Estes são bugs REAIS no fluxo em produção, não só gaps de documentação. Relevantes porque (a) o
site compartilha o mesmo banco e pode ter que lidar com dados sujos deixados por eles, e (b) não
devem ser reintroduzidos ao portar lógica pro site/RPC.

**Nenhum destes bugs existe mais no JSON do repo** (0022, 0024, 0025 e 0027: escritas e relatórios
do bot passam pelas funções do banco — ver seções "Bot: todas as escritas pelo banco" e
"Relatórios do bot"). Ficam descritos porque explicam dados antigos.

1. **[Crítico] Exclusão de registro de leite não é segura de fato.** No fluxo `deletar_registro`
   (leite), o `DELETE` no Supabase roda **antes** de pedir confirmação SIM/NAO — a mensagem de
   confirmação é decorativa, o registro já foi apagado quando o usuário a lê. Contradiz a regra 6
   acima e a própria instrução do prompt da IA ("nunca execute a exclusão você mesmo"). Comparar
   com `deletar_financeiro`, que implementa a confirmação corretamente.
2. **Relatório reprodutivo individual não calcula projeção 305d / persistência.** Um filtro
   compara `controle_leite.id` com o `id` de uma cobertura (UUIDs de tabelas diferentes, nunca
   batem), então essa busca praticamente sempre retorna vazia. O relatório reprodutivo **geral**
   (sem filtrar por vaca) não tem esse bug e funciona.
3. **`atualizar_registro` (corrigir lançamento de leite) provavelmente não funciona.** O INSERT de
   `controle_leite` nunca grava `periodo` (fica `NULL`), mas a busca de atualização filtra por
   `periodo = entidades.periodo || 'dia_inteiro'` — `NULL != 'dia_inteiro'` no Postgres, então a
   busca não encontra o registro pra atualizar na prática.
4. **`atualizar_registro` (leite) não trata "não encontrado".** Ao contrário do fluxo espelho em
   financeiro, vai direto pro UPDATE sem checar se algo foi encontrado antes — tende a falhar
   silenciosamente.
5. **Diagnóstico de prenhez atualiza por `vaca_id`, não a cobertura mais recente** — ver regra 3
   acima.
6. **`remoteJid` hardcoded no nó de envio de resposta** — toda resposta do bot vai pro mesmo
   número de WhatsApp fixo, independente de quem mandou a mensagem original. Provavelmente
   artefato de ambiente de teste (só um produtor testando hoje), mas bloqueante pra uso
   multi-fazenda real caso ainda esteja assim quando o site for ao ar. **Corrigido no JSON do repo
   (0022)**: os 3 nós de envio usam o remoteJid do webhook — vale só depois de reimportar no n8n.
7. **`usuarios_whatsapp.ativo` nunca é checado** — corrigido no JSON do repo (0024): "Acesso
   Liberado?" exige usuário ativo. Antes disso o nó só aceitava a conversa do número consigo mesmo,
   então produtores de outros números eram ignorados.
8. **`tipo_relatorio='geral'` não tem branch próprio** — o switch só trata explicitamente
   `reprodutivo` e `cadastro`; qualquer outro valor (incluindo `geral` e `leite`) cai no relatório
   de produção de leite.

## Programa de doação de sêmen (0018_programa_semen.sql)

- `touros`: catálogo central (sem propriedade_id). Só o gestor escreve; qualquer usuário logado lê.
- `entregas_doses`: o gestor registra a entrega (pode corrigir/excluir enquanto não confirmada); a
  fazenda confirma via `confirmar_recebimento_doses`. Só entregas confirmadas entram no saldo.
- Saldo (view `saldo_doses`) é sempre calculado: recebidas − coberturas com `dose_programa` −
  baixas, **somando `coberturas_historico`** (registrar_parto arquiva coberturas; sem o histórico a
  dose "voltaria" a cada parto). Excluir a cobertura devolve a dose.
- **Entidade beneficiada** (0048): a fazenda recebe as doses por uma entidade (associação,
  cooperativa…). Cada entrega tem a fazenda E a entidade (`entregas_doses.entidade_id`, tabela
  `entidades` com nome/responsável/telefone, achada ou criada pelo nome em
  `gestor_salvar_entidade`) e a quantidade de kits (`entregas_doses.kits`). O produtor vê "retirar
  com <entidade> · responsável · telefone" na entrega pendente.
- **Performance por entidade** (0049, aba Entidades do gestor): a fazenda conta em toda entidade
  por onde recebeu doses (vínculo pelas entregas — decisão do usuário; sem entrega, fica fora).
  `indicadores_entidades_fazendas()` (uma linha por entidade × fazenda, régua de
  calcular_indicadores) e `indicadores_entidades()` — desde 0050 em **MÉDIA POR FAZENDA**
  (faturamento, despesa, custo/receita/sobra por litro, produção, L/vaca/dia, IEP, concepção):
  a ideia é comparar eficiência entre entidades; só doses/kits/gestações/nascidos são totais. A tela
  mostra a "Média geral" (cada fazenda uma vez) e pinta verde/vermelho contra ela. Só gestor vê.
- Entidade tem CNPJ (0050, dígitos verificadores em `_cnpj_valido`, único). Cadastro/edição só na
  aba Entidades; a entrega (aba Programa) escolhe numa lista das entidades cadastradas e grava o
  `entidade_id` direto (12/10/2026 — antes criava pelo nome dentro da entrega;
  `gestor_salvar_entidade` continua no banco, sem uso pela entrega).
- **Kits e doses pela entidade** (0068, aba Entidades → "Kits e doses"): o kit de inseminação é doado à
  ENTIDADE (`kits_inseminacao`, um por patrimônio, com o processo de doação; os 87 kits da CODEVASF de
  25/11/2026 entram pela própria migration, ligados pelo CNPJ) e vai pra uma fazenda OU um técnico como
  cessão de uso (`propriedade_id`/`tecnico_id` + `cedido_em`; vazio = na entidade; sem histórico de
  cessões). As doses passam pela entidade: o gestor registra as que ela recebeu
  (`entregas_doses_entidade`) e a entrega pra fazenda/técnico sai do saldo (`saldo_doses_entidade`;
  trigger recusa entrega sem saldo e recusa apagar doses já repassadas; transferência do técnico não
  conta). A entrega não pede mais "quantidade de kits" (a coluna `kits` fica com o que já foi gravado).
  Só o gestor vê e escreve (a entidade não tem conta).
- **Kit cedido leva as doses** (0069): o kit SEMPRE vai com as doses dele (decisão do usuário). Ceder
  (`gestor_ceder_kit`) com "Entregar também as doses do kit" cria, na mesma transação, uma entrega por
  touro de `kit_composicao` (doses por kit; CODEVASF = 220: Holandês 70, Holandês sexado 40, Girolando ¾
  35, Girolando 5/8 35, Girolando ¾ sexado 20, Girolando 5/8 sexado 20). A entrega guarda `kit_id`: as
  doses de um kit saem uma vez só (devolvido e cedido de novo, vai sem doses).
- **Kit com quem recebe** (0074): a fazenda ou o técnico vê o kit em Reprodução (`kits_comigo`;
  `kit-inseminacao.tsx`) com o aviso de que o kit e o botijão ficam sob a responsabilidade dele, e
  confirma UMA vez (`confirmar_recebimento_kit`: grava `recebido_em/por` no kit e confirma as entregas com
  esse `kit_id`; elas saem da lista de confirmação touro a touro). Cessão nova zera o recebimento
  (trigger). Quem recebe registra o abastecimento do botijão DO KIT (`registrar_abastecimento_kit`, foto
  em `kit/<kit_id>/`): com a fazenda vira despesa dela; com o técnico, `propriedade_id` nulo e sem
  despesa. Abastecimento da fazenda que tem UM kit (site antigo/WhatsApp) vai pro kit por trigger.
  Alerta (`alertas_kits()`, seção própria em Alertas do gestor, todas as fazendas): kit cedido com mais
  de 60 dias desde o último abastecimento posterior à cessão — ou desde a cessão, se nunca abasteceu.
  Fazenda com kit sai do `botijao_sem_abastecer` antigo (não alerta duas vezes).
- Fazenda "participa" do programa = tem alguma linha em `entregas_doses`. Sem isso, o site do
  produtor/técnico não mostra nada do programa (catálogo de touros e dose na cobertura, Reprodução
  e Lançar no campo; bloco "Programa de sêmen" nos Índices). A comparação com a linha de base da
  adesão fica só no painel do gestor (aba Programa).
- **Doses com o técnico** (0055): o gestor entrega pra fazenda OU pra um técnico (`+ Nova entrega` →
  Para um técnico; lista por `listar_tecnicos_programa`). Tabelas próprias `entregas_doses_tecnico` e
  `baixas_doses_tecnico` (as consultas antigas de `entregas_doses` não mudam); saldo em
  `saldo_doses_tecnico` (view sem security_invoker, filtra por auth.uid() — o técnico vê o dele, o
  gestor e a service role veem todos). O técnico confirma (`confirmar_recebimento_doses_tecnico`),
  usa na cobertura pelo site/Lançar no campo (`coberturas.dose_tecnico_id`; "De quem é a dose" quando
  fazenda e técnico têm saldo; o WhatsApp do produtor só usa dose da fazenda), registra perda e passa
  doses pra uma fazenda (`transferir_doses_tecnico` → entrega da fazenda com `origem_tecnico_id`; sai
  do saldo dele na hora, entra no da fazenda quando ELA confirma; ele cancela enquanto pendente).
  Concepção e nascidos contam na fazenda da vaca. Trigger no `coberturas_historico` copia
  `dose_tecnico_id` ao arquivar. Ainda fora: alerta de entrega ao técnico sem confirmação e doses de
  técnico nos totais da aba Entidades.
- `baixas_doses` (0021): dose que sai do saldo sem virar inseminação (perda, descarte,
  transferência). A fazenda registra/desfaz via `registrar_baixa_doses`/`deletar_baixa_doses`.
- Coberturas do bot gastam dose desde 0022 (ver seção do bot abaixo).
- `indicadores_reprodutivos_programa` (0021): por fazenda, só doses do programa — taxa de
  concepção (positivas ÷ diagnosticadas; pendentes fora), doses por prenhez, gestações em curso,
  nascimentos. `bezerros.dose_programa` marca o bezerro nascido de dose do programa.
- registrar_parto (desde 0021) só vincula cobertura positiva que **ainda não gerou parto** — antes,
  um segundo parto sem cobertura nova herdava a cobertura (e o touro/dose) do parto anterior.
- `registrar_cobertura`/`atualizar_cobertura` bloqueiam dose sem saldo (`_garantir_saldo_dose`).
- `bezerros.touro_id` (pai) é gravado em registrar_parto a partir da cobertura vinculada — fica no
  bezerro porque `bezerros.parto_id` é zerado quando a lactação é arquivada.
- O gestor escreve só em touros, entregas, adesões e acessos de técnicos (0023); as RPCs de dados
  da fazenda continuam sem enxergá-lo.

- **Acompanhamento na aba Programa** (0064): "Botijão de nitrogênio" (view `botijao_situacao`: último
  abastecimento, nível, dias, gasto 12 meses; fazendas do programa + quem já registrou) e "Evolução das
  inseminações" (view `programa_inseminacoes_mes`, mesma base de `indicadores_reprodutivos_programa`;
  barras por mês do resultado — prenhe/vazia/aguardando — e "Vacas prenhes agora" das fazendas do
  programa). `alertas_reprodutivos` ganhou `botijao_sem_abastecer`: >60 dias desde o último registro
  (`DIAS_ALERTA_BOTIJAO` em `src/lib/programa.ts`, mesmo número do SQL); quem nunca registrou não alerta.

### Adesão e linha de base (0019_adesao_linha_base.sql)

- `adesoes_programa`: uma linha por fazenda, com data de adesão e a linha de base **gravada**
  (congelada — lançamento retroativo não muda o ponto de partida). O gestor registra; o sistema
  sugere os valores via `sugerir_linha_base` e o gestor revisa (fazenda nova não tem histórico, aí
  vale o diagnóstico da visita).
- `calcular_indicadores(propriedade, data)` é a régua única da linha de base e do valor de hoje
  (`indicadores_atuais_programa()`): litros/vaca/dia = média das pesagens (soma por vaca/dia) nos
  30 dias até a data; produção/dia = isso × vacas em lactação; receita/despesa = média dos meses com
  lançamento nos 12 meses até a data; custo/litro = despesa mensal ÷ (produção/dia × 30). Rebanho
  usa o status ATUAL das vacas (não há histórico de status).

## Painel do gestor (0020_gestor_dados_reais.sql)

- Todas as abas leem dados reais, agregados no banco: `leite_diario_propriedade` e
  `financeiro_diario_propriedade` (uma linha por fazenda/dia, incluindo lactações arquivadas),
  `resumo_fazendas` (rebanho, último lançamento, IEP, WhatsApp de contato) e
  `indicadores_todas_fazendas()` (régua de calcular_indicadores).
- **Limite de 1000 linhas do PostgREST** (max_rows padrão do Supabase): uma consulta maior é cortada
  sem erro. TODA leitura de lista em src/lib/cached-data.ts passa por `buscarTodasPaginas` — ao
  criar uma nova, use o helper e termine a ordenação num campo único (ex.: id).
- Aba Agente lê `interacoes_log`, mas o workflow do bot exportado no repo **não grava** nessa
  tabela: a tela fica vazia até o bot ganhar um nó de insert (propriedade_id, intencao_detectada,
  mensagem_recebida, resposta_enviada).

## O que NÃO existe ainda (gaps conhecidos)

- Touro/sêmen: `coberturas.touro_semen` (texto, 0006) e, desde 0018, `touro_id` do catálogo
  central. Até 0022 o bot gravava o texto num campo `touro`; coberturas antigas do bot podem ter o
  touro só ali (ou em lugar nenhum, se essa coluna não existir no banco)
- `patrimonio` não tem nenhuma integração com o bot ainda
- **Decisão (2026-10-11): custo por litro usa só as despesas correntes** (lançamentos de despesa do
  `financeiro`, em `calcular_indicadores`). Patrimônio/depreciação NÃO entra nessa conta — não
  acrescentar.

## Telefone e status reprodutivo (0024_telefone_status_reprodutivo.sql)

- `usuarios_whatsapp.telefone` é gravado só com dígitos e com 55 (trigger). A comparação com o
  número do WhatsApp usa `_telefone_chave`, que ignora o nono dígito (o JID do WhatsApp de muitos
  celulares brasileiros vem sem ele). O bot identifica o usuário por `bot_identificar_usuario`
  (nó "Identificar Usuario"); nunca comparar telefone com `=` direto.
- `vacas.status_reprodutivo` é recalculado por trigger em `coberturas` (site e bot), a partir da
  cobertura mais recente da lactação atual: nenhuma → vazia, pendente → vazia_em_servico,
  positivo → prenhe, negativo → vazia. Edição manual vale até a próxima mudança de cobertura.
- Bot, nó "Acesso Liberado?": processa mensagem de usuário cadastrado e ativo (não grupo) ou a
  conversa do número consigo mesmo (teste), e só de eventos da instância do bot
  (`body.instance === 'Gestao Pec'` desde 16/11/2026, número +55 85 9620-7701; antes 'Adam Rubens',
  'Gabriel Bandeira' e 'Assis Rubens') — outra instância com
  webhook pro mesmo n8n repassava as mensagens que ELA recebia (2026-10-11). Trocou a instância? Mude
  ali, no `instanceName` dos nós da Evolution e na credencial dos 3 nós de envio ("Evolution GestaoPec", id ZlqMlFl3fCBjkcv4, desde 26/11/2026;
  antes "Evolution Adam", id qFPyWQxioJ8lY37f).
- **Modo teste** (04/11/2026; JSON do repo com `false` desde 12/11/2026 — vale só depois de reimportar no n8n): `const MODO_TESTE = true` dentro da expressão do "Acesso Liberado?" E do
  "Avisar Acesso Bloqueado?" — com true, o bot só responde à conversa do número consigo mesmo (o
  número do agente também é WhatsApp pessoal). Pra abrir pros produtores, trocar pra false nos dois.
- **O workflow publicado precisa ser o do repo.** Em 04/11/2026 o n8n estava rodando outro workflow
  ("AgenteGestãoPec", versão antiga que grava direto nas tabelas, sem as regras do banco, e com um
  cadastro pelo WhatsApp chamando `bot_status_cadastro`/`bot_concluir_cadastro`, que não existem).
  Mudança no n8n: exportar e trazer pro repo; não editar só na tela. Desativado recebe aviso; número não cadastrado é
  ignorado em silêncio (a instância pode ser um número pessoal).
- Falha no bot: o nó "Guardar Remetente (Erro)" grava no Redis (`exec_remetente:<execução>`, 15
  min) quem mandou a mensagem — ele tem que ficar ACIMA do "É Áudio?" na tela: com executionOrder
  v1 o n8n roda os ramos da mesma saída um por vez, o mais alto primeiro; abaixo, o erro parava a
  execução antes de gravar (teste 9.8); o workflow `fazenda-leite-erros.json` (Error Trigger) lê isso,
  avisa o produtor que a mensagem pode não ter sido registrada e grava `intencao_detectada='erro'`
  em interacoes_log. Precisa estar selecionado em Settings → Error workflow do workflow principal,
  e o workflow de erros precisa estar **publicado** (não só salvo) pra aparecer nessa lista.
- Datas de "hoje" no site: sempre `hojeBrasil()` de `src/lib/datas.ts` (fuso de Fortaleza), nunca
  `new Date().toISOString()`.

## Limite diário do bot (0059_limite_bot.sql)

- Cada fazenda tem uma cota de interações por dia com o bot (fuso de Fortaleza): padrão 30
  (`_limite_bot_padrao()`), ou `propriedades.limite_bot_dia` quando o gestor muda (aba Acessos →
  "Limite do WhatsApp"; `gestor_definir_limite_bot`, vazio = padrão; `gestor_uso_bot` mostra o uso de
  hoje). Todos os números da fazenda dividem a cota.
- Interação = chamada da IA. No n8n, a saída "não" do "Tem Pendência Delete?" passa por "Consumir
  Interação (RPC)" (`bot_consumir_interacao`, contador atômico em `bot_uso_diario`) antes do AI Agent: o
  SIM/NÃO de exclusão e a foto sem legenda não contam e nunca são bloqueados. Mensagens juntadas pelo
  buffer contam uma vez.
- Estourou: o bot avisa UMA vez no dia (nó "Mensagem Limite Diário", log com
  `intencao_detectada='limite_diario'`) e depois fica em silêncio. Áudio acima do limite ainda é
  transcrito (o Whisper roda antes do buffer). Se a RPC falhar, o bot segue respondendo (não trava por
  erro no banco). Vale só depois de reimportar o workflow no n8n.

## Acesso de técnicos (0023_acesso_tecnicos.sql)

- O vínculo é a própria `usuarios_propriedades` (0001), com `papel='tecnico'`. Toda RPC/policy só
  confere "existe vínculo", então o técnico lê e escreve tudo da fazenda, como o produtor; com
  mais de uma fazenda, o seletor do cabeçalho troca entre elas.
- Quem concede/remove (`vincular_tecnico` por e-mail, `desvincular_tecnico`): o produtor da fazenda
  (modal da fazenda → Acessos) ou o gestor (aba Técnicos — necessário pra fazenda só-WhatsApp, que
  não tem produtor com conta). O técnico não concede acesso de técnico; vínculo de produtor nunca sai
  por aqui. Desde 0063 o técnico da fazenda libera o PRODUTOR (seção abaixo).
- O técnico cria a conta antes (login → Cadastre-se → "Sou técnico", ou Google): conta sem
  `nome_propriedade` no metadata não cria fazenda (trigger de 0013).

## Censo do rebanho

- Quadro status produtivo × reprodutivo no topo da tela Vacas (`vacas/censo-rebanho.tsx`),
  calculado no cliente a partir da lista de vacas; tocar num número filtra a lista. Status fora do
  vocabulário (ou nulo) conta como "Outro" pra fechar com o total.

## Bot: todas as escritas pelo banco (0025_bot_funcoes_banco.sql)

- Leite, diagnóstico, cadastro/correção de vaca e financeiro do WhatsApp passam por funções
  `bot_*` (nós "... (RPC)" no workflow), com a mesma regra do site — o n8n não grava mais direto
  em tabela nenhuma. Todas devolvem `{ok, mensagem}`; o nó "Confirmar ..." seguinte só repassa a
  mensagem.
- Leite (`_registrar_leite`, também usado pelo site): litros entre 0 e 100, data não futura (fuso
  de Fortaleza, `_hoje_fazenda()`) e não anterior ao parto ativo; mesma ordenha repetida no mesmo
  dia é recusada; vaca com status "seca" é recusada (0040 — a secagem não fecha a lactação, então
  o parto continua ativo; as telas de Leite e Pesagem também não listam vaca seca). Corrigir/apagar com mais de uma ordenha no dia usa o período falado; sem dar pra
  saber qual, responde listando as opções em vez de adivinhar.
- Exclusões (leite e financeiro) continuam em duas etapas: `bot_localizar_*_exclusao` devolve a
  pergunta e o id (pendência no Redis); só depois do SIM `bot_excluir_*` apaga, conferindo que o
  registro é da fazenda do telefone.
- Corrigir/apagar financeiro exige categoria ou data (antes pegava o lançamento mais recente da
  fazenda). Categoria gravada pelo bot é normalizada no banco (`_categoria_normalizada`).

## Testes automáticos

- `npm test`: `tests/indicadores.test.mjs`, `tests/offline.test.mjs` (filas do celular + service
  worker, com rede simulada) e `tests/banco.test.mjs` (banco montado do zero num Postgres em
  memória — PGlite — + `supabase/tests/rpc_tests.sql` inteiro + dados de exemplo). Não toca na
  produção. `npm run typecheck` = tsc.
- GitHub Actions (`.github/workflows/verificacao.yml`) roda lint, tipos, testes e build a cada push.
  Migration nova ou regra nova: acrescente o teste em `rpc_tests.sql` (ou num `tests/*.test.mjs`)
  no mesmo commit.

## Homologação e banco do zero

- As tabelas originais (propriedades, vacas, partos...) NÃO são criadas por nenhuma migration — o
  estado anterior à 0001 está em `supabase/base/0000_esquema_original.sql`.
- `node scripts/montar-banco.js [--com-dados]` junta 0000 + todas as migrations (+ a Fazenda
  Demonstração) em `supabase/homologacao/banco_completo.sql`, pra um Supabase novo. Verificado:
  banco montado do zero + `rpc_tests.sql` inteiro passam (Postgres 16 e 18).
- Migration nova precisa continuar funcionando nos dois caminhos: em cima da produção e no banco
  montado do zero. Ao acrescentar coluna em tabela original, use `add column if not exists`.
- Passo a passo do ambiente (Supabase, Easypanel, n8n): `deploy/HOMOLOGACAO.md`.
- E-mail do Auth (confirmação, senha) por SMTP próprio no Brevo: `deploy/SMTP_BREVO.md`. O e-mail
  padrão do Supabase só manda poucos por hora — trava cadastro em grupo. Links dos modelos passam
  por `/auth/confirm` (token_hash).
  `scripts/workflow-homologacao.js` gera as cópias dos workflows sem as credenciais de produção.

## Deploy por imagem (08/12/2026)

- `Dockerfile` (Next `output: "standalone"`) → `.github/workflows/imagem.yml` monta e publica
  `ghcr.io/assisruben/gestaoapp` depois que a Verificação passa no main; com os secrets
  `COOLIFY_WEBHOOK` + `COOLIFY_TOKEN`, manda o Coolify implantar e espera `/api/saude?vivo=1`
  responder com o commit (15 min). Hospedagem: Coolify na VPS nova (dez/2026; antes Easypanel). Só as
  `NEXT_PUBLIC_*` entram no build (secrets do GitHub); service role e chaves vão no Environment do
  Coolify. Passo a passo e como voltar versão: `deploy/README.md`.
- `GET /api/saude` (público, fora do proxy): banco + fila do WhatsApp parada há mais de 2 min → 503;
  `?vivo=1` é o HEALTHCHECK do contêiner (não consulta o banco).
- Rodar a imagem ou o site no computador contra a produção: `BOT_FILA=false`, senão a fila local
  disputa as conversas com o site no ar.

## Backup do banco

- `.github/workflows/backup.yml`: pg_dump diário (03:00 Fortaleza) de public/auth/storage, criptografado
  (gpg AES-256, secret `BACKUP_PASSPHRASE`) e guardado como artefato por 30 dias. O repositório é PÚBLICO:
  o dump nunca pode sair sem criptografia. Fotos do Storage não entram. Configuração e restauração:
  `deploy/BACKUP.md`.

## Visitas técnicas (0032_visitas.sql)

- `visitas` (data, observações, autor + `autor_nome` gravado) e `recomendacoes` (texto, prazo,
  concluída em/por). Escrita só por `registrar_visita`, `concluir_recomendacao` (qualquer vínculo
  da fazenda marca/desmarca) e `excluir_visita` (só o autor); leitura por RLS pra quem tem vínculo.
- `/relatorio`: formulário da visita + histórico com as recomendações marcáveis (não imprime). O
  resumo da fazenda (PDF e gestor) mostra "Recomendações em aberto" e a última visita.

## Diagnóstico de dados antigos

- `supabase/diagnosticos/dados_antigos.sql`: só leitura, roda no SQL Editor e lista sujeira deixada
  por bugs antigos (categorias, diagnóstico repetido em cobertura antiga, número de vaca repetido,
  bezerros sem número/sexo, lactação duplicada, leite em dobro, telefone fora do formato, fazenda
  órfã). A correção vira migration depois de revisar o resultado — não corrigir às cegas.

## Lembretes diários pelo WhatsApp (0031_lembretes.sql) — SUSPENSOS (0043)

- **Suspensos desde 11/10/2026**: a instância é Evolution (API não oficial) e disparo iniciado pelo
  número pra várias fazendas arrisca bloquear a conta. Workflow despublicado; site esconde a opção
  (`LEMBRETES_WHATSAPP_DISPONIVEL` em `fazenda-modal.tsx`); `bot_acao` responde que não está
  disponível. Pra voltar (API oficial da Meta ou resumo por e-mail): ligar a constante e rever
  `bot_acao`. Respostas do bot (inclusive o aviso de erro) continuam — são reativas, não disparo.

- Workflow separado `fazenda-leite-lembretes.json` (6h, fuso de Fortaleza; tem também "Testar
  agora"): `lembretes_do_dia()` devolve uma linha por fazenda com lembrete LIGADO e pendência no
  dia (secar ≤7 dias/atrasada, diagnóstico com cobertura de 30+ dias, parto ≤7 dias ou atrasado até
  15, leite sem lançamento há 3+ dias); envia pelo Evolution; `marcar_lembrete_enviado` evita
  repetir no mesmo dia; grava `intencao_detectada='lembrete'` em interacoes_log.
- `propriedades.lembretes_whatsapp` vem DESLIGADO; o produtor liga no modal da fazenda (Dados
  gerais). O workflow vem despublicado — nada sai até publicar no n8n.

## Autoria (0030_autoria.sql)

- `controle_leite`, `coberturas`, `partos`, `financeiro`, `vacas`, `bezerros` têm `criado_por`,
  `criado_via` ('site' | 'whatsapp'), `atualizado_por`, `atualizado_em`, preenchidos por trigger
  em toda escrita (`auth.uid()` nulo = bot). Não precisa passar nada nas funções.
- Arquivar a lactação copia período e autoria pro `controle_leite_historico` (trigger no histórico).
- **Conta excluída** (0065): o banco zera `criado_por`/`atualizado_por` (on delete set null) e o trigger
  aceita isso sem marcar o registro como alterado. Antes o trigger devolvia o valor antigo, os registros
  ficavam apontando pra conta inexistente e uma segunda alteração na mesma linha (na mesma transação)
  falhava com `vacas_criado_por_fkey` — travou a limpeza das fazendas de teste em 24/11/2026.
- Site: linha "Lançado por ... / alterado por ..." nos formulários de edição de leite, financeiro,
  cobertura e parto; nomes via `getNomesUsuarios` (acessos da fazenda, 0023).

## Bezerra vira vaca (0029)

- `promover_bezerro` (botão "Virou vaca" em Bezerros): cria a novilha com o mesmo número e liga
  bezerro ↔ vaca direto (sem a heurística de `cadastrar_vaca`). Macho/natimorto recusado.
- **Bezerro com nome** (0071): `bezerros.nome`, gravado por `definir_nome_bezerro` (tela Bezerros, depois
  de cadastrar/atualizar). Ao virar vaca (qualquer caminho que liga `vaca_id_gerada`), trigger passa o
  nome pra vaca se ela não tem nome e nenhuma outra vaca da fazenda usa esse nome. O bot não acha
  bezerro pelo nome, só vaca.

## Resumo da fazenda (gestor e relatório de visita)

- Produção/dia e L/vaca/dia do resumo vêm de `calcular_indicadores` (mesma régua do ranking e da
  linha de base) — não da média do total diário da fazenda, que subestima com pesagem espalhada.
- **Índices da fazenda pro produtor** (12/10/2026): `carregarIndicadoresFazenda`
  (`src/lib/indicadores-fazenda.ts`) + `IndicadoresFazendaView` — L/vaca/dia, produção/dia,
  receita e despesa por mês, custo por litro, receita por litro (receita ÷ litros do mês) e sobra
  por litro; taxa de concepção, doses por prenhez, gestações e nascidos do programa de sêmen (só
  pra fazenda que participa). Sem comparação com a adesão (12/10/2026: fica só no gestor). Aparece no Início, no relatório da visita e
  no resumo do gestor — mesmos números do ranking.
- `carregarResumoFazenda` (`src/lib/resumo-fazenda.ts`) + `ResumoFazendaView`
  (`src/app/resumo-fazenda-view.tsx`): rebanho, médias (produção/dia, L/vaca/dia, projeção 305,
  IEP, dias em aberto), pendências (secar, diagnóstico, partos previstos), tabela das lactações
  com os indicadores da ficha, produção 60 dias e financeiro 6 meses. Usa service role: quem chama
  valida o acesso.
- `/relatorio` (produtor/técnico, fazenda atual) e `/gestor/fazendas/[id]` (gestor, só leitura)
  usam o mesmo resumo; "Imprimir / salvar PDF" usa o print do navegador (cabeçalho e navegação
  somem na impressão).
- Aba Alertas do gestor: seção Reprodução lê `alertas_reprodutivos()` (0028) — diagnóstico +45
  dias, secagem/parto atrasados, vazia +120 dias em lactação, doses sem confirmação +7 dias. O
  botão de documento de cada alerta abre o resumo da fazenda.

## Entrada de fazendas e produtores (0044, 0046, 0047)

- **O produtor se cadastra no site primeiro** — o cadastro "Sou produtor" cria a fazenda e grava o
  WhatsApp (obrigatório desde 12/10/2026), que é o que libera o número pro bot ("Acesso Liberado?"
  ignora número não cadastrado). Roteiro: `deploy/ENTRADA_PRODUTORES.md`.
- Conta sem fazenda (entrou com Google): a tela "Sua conta ainda não tem fazenda" tem "Sou
  produtor: cadastrar minha fazenda" (`criar_minha_fazenda`, 0047) — mesma coisa do cadastro;
  WhatsApp de outra fazenda é recusado.
- Exceção: gestor → Acessos → **Cadastrar fazenda** (`gestor_criar_fazenda`) pra quem não consegue
  se cadastrar; o WhatsApp fala com o bot na hora.
- Conta do site de quem já usa o bot: o produtor se cadastra normal em "Sou produtor" com o
  WhatsApp da fazenda; o trigger de cadastro (`handle_new_user_signup`, 0046) vê que o número já é
  de uma fazenda (`_telefone_chave`) e NÃO cria outra — a conta fica sem fazenda e a tela "Falta
  liberar seu acesso" explica. O gestor (ou o produtor dono) liga pelo e-mail em "Dar acesso ao
  site" → Produtor (`vincular_produtor`; técnico da fazenda vira produtor). Nunca liga sozinho pelo
  número (bastaria digitar o de outra pessoa). Só o gestor remove produtor (`desvincular_produtor`).
- **Aviso antes de criar a conta** (0054, `whatsapp_ja_cadastrado`, chamada sem login, só sim/não):
  ao sair do campo WhatsApp no "Sou produtor", o site confere o número; se já é de uma fazenda,
  mostra o aviso e pede a caixinha "A fazenda é minha" pra seguir. A tela sem fazenda desse caso
  diz "Sua fazenda já está no Gestão Pec" (não a de técnico) e oferece cadastrar com o número certo.
- Campos de WhatsApp usam `CampoTelefone` (`src/app/campo-telefone.tsx`): máscara (85) 99999-9999.
- Senha com olho (`CampoSenha`) no login, cadastro e nova senha; cadastro pede "Confirmar senha"
  (conferido também no servidor).
- Localização da fazenda: `CampoLocalizacao` ("Usar minha localização" pelo GPS + "Ver no mapa")
  no cadastro, no "cadastrar minha fazenda" e no modal da fazenda; o cadastro grava
  latitude/longitude do metadata (trigger, 0048) — é o ponto do mapa do gestor.

## Produtor liberado pelo e-mail (0063_tecnico_libera_produtor.sql)

- Modal da fazenda → Acessos → "Dar acesso ao produtor" (produtor e técnico da fazenda) e gestor →
  Dar acesso ao site → Produtor: digita o e-mail, confere ("Está certo") e libera. Sem conta com esse
  e-mail, o site cria uma já confirmada (service role, nome = `nome_produtor` da fazenda) e manda o
  e-mail "Criar nova senha" (modelo Reset Password, o do Esqueci minha senha); com conta, só liga.
- `src/lib/liberar-produtor.ts`: confere `pode_liberar_produtor` com a sessão ANTES de criar a conta
  (a service role não sabe quem pediu); `vincular_produtor` confere de novo; se a ligação falhar, a
  conta recém-criada é apagada. Permissão: `_pode_liberar_produtor` = gestor, produtor ou técnico com
  vínculo na fazenda. Remover produtor continua só com o gestor.

## Fazendas de acompanhamento (0056)

- Produtores acompanhados de graça (sem plano pago) não têm acesso: a fazenda é cadastrada SEM
  WhatsApp (o bot ignora) e sem conta de produtor, e um técnico opera tudo. `propriedades.plano` =
  'pagante' (padrão) | 'acompanhamento'. O painel do gestor ESCONDE essas fazendas por padrão (Visão
  Geral, Ranking, Alertas e planilhas exportadas — senão geram alerta de "sem lançamento" e puxam as
  médias); o botão "Acompanhamento" no cabeçalho liga/desliga (cookie `gestor_ver_acompanhamento`,
  `src/lib/gestor-plano.ts`). Acessos, Programa e Entidades mostram todas.
- Quem cadastra: só técnico autorizado pelo gestor (`tecnicos_cadastradores`; aba Acessos → "Técnicos
  que cadastram fazendas" — não vale o `perfil: tecnico` do metadata, o usuário edita isso). Página
  `/fazendas` (botão "Cadastrar fazendas" no Início e na tela sem fazenda): uma fazenda ou planilha
  (`src/lib/planilha-fazendas.ts`, modelo .xlsx na tela, "Conferir" antes de gravar, só as certas).
  RPCs `tecnico_criar_fazenda`, `tecnico_criar_fazendas(linhas, gravar)`: criam a fazenda e ligam quem
  criou como técnico. Retirar a autorização não apaga fazenda nem acesso.
- Virar pagante: NÃO deixar o produtor usar "Sou produtor" (sem WhatsApp na fazenda, criaria outra
  fazenda). Cadastrar o WhatsApp na fazenda, o produtor criar a conta com o mesmo número e o gestor ligar
  pelo e-mail (Dar acesso ao site → Produtor). O gestor também cadastra fazenda sem WhatsApp
  (`gestor_criar_fazenda`).

## Botijão de nitrogênio (0058_botijao_nitrogenio.sql)

- Tela Reprodução, bloco "Botijão de nitrogênio" (`reproducao/botijao-nitrogenio.tsx`). Uma fazenda = um
  botijão (sem cadastro de botijão). Produtor e técnico (qualquer vínculo) registram: data, nível em cm
  (0–200), valor pago e FOTO obrigatória.
- `registrar_abastecimento_botijao` grava o abastecimento E uma despesa em `financeiro` (categoria
  'inseminacao artificial') na mesma transação; `excluir_abastecimento_botijao` apaga os dois e devolve o
  caminho da foto. Exclusão em dois cliques no site.
- Foto no bucket privado `botijao` do Storage (`<propriedade_id>/<arquivo>`), sem policy de Storage: o site
  envia/remove/assina (URL de 1h) com a service role depois de conferir a fazenda (`src/lib/botijao.ts`,
  actions em `reproducao/actions.ts`). O celular reduz a foto (1600 px, JPEG 80%) antes de enviar. A
  migration só cria o bucket se o schema `storage` existir (não existe no PGlite dos testes).
- **Bot** (`bot_registrar_botijao`, ramo `registrar_botijao` de `bot_acao`; regra única em
  `_registrar_abastecimento_botijao`, a mesma do site): o produtor manda a FOTO da régua com a legenda
  ("abasteci o botijão, nível 42 cm, 180 reais"). No n8n: "É Foto?" (antes do "É Áudio?") → "Extrair Foto"
  (base64 da Evolution, o mesmo "Webhook Base64" do áudio) → "Guardar Foto (Storage)" (bucket `botijao`, pasta da
  fazenda) → caminho no Redis `botijao_foto:<telefone>` (15 min) → legenda segue o buffer/IA como texto
  (intenção `outras_acoes`, acao `registrar_botijao`, entidade `nivel_cm`/`valor`/`data`); "Ler Foto Botijão
  (Redis)" entrega o caminho ao `bot_acao`. Foto sem legenda: o bot pede a legenda. Cada foto vale um
  abastecimento só (recusa repetida); sem foto, nível ou valor o bot pergunta e não grava.
  Vale só depois de reimportar o workflow no n8n; foto enviada e não usada fica no Storage.
- **Mídia pela Evolution (16/11/2026)**: a instância "Gestao Pec" não manda o base64 no webhook (só a
  url criptografada do WhatsApp), mesmo com "Webhook Base64" ligado. "Baixar Foto (Evolution)" e
  "Baixar Áudio (Evolution)" pedem a mídia em `{server_url}/chat/getBase64FromMediaMessage/{instance}`
  (apikey e server_url vêm no próprio webhook) antes de "Extrair Foto"/"Extrair Áudio Base64"; o base64
  do webhook continua valendo como reserva.

## Perfil da fazenda (0053_perfil_fazenda.sql)

- Perguntas pros relatórios: área total e usada pro leite (ha), pasto irrigado (+ ha), raça
  predominante, inseminação (desde quando), mão de obra (+ nº de pessoas), ordenha (manual/mecânica,
  1–3 por dia), destino do leite, tanque. Opções e rótulos em `src/lib/perfil-fazenda.ts`; campos do
  formulário em `src/app/campos-perfil.tsx` (nomes `perfil_<campo>`, lidos por `perfilDoFormulario`).
- **Histórico com data**: `perfis_fazenda` (uma linha por dia em que mudou; mudança no mesmo dia
  corrige a linha do dia; sem mudança não grava). Perfil de hoje: view `perfil_fazenda_atual`. Escrita
  só por `salvar_perfil_fazenda` (vínculo da fazenda) → `_salvar_perfil_fazenda`, que recebe só os
  campos respondidos (o resto continua). É o que deixa o relatório mostrar antes × depois.
- Cadastro "Sou produtor" e "cadastrar minha fazenda" pedem só 3 (área pro leite, irrigação, raça);
  vão no metadata `perfil` (o trigger de cadastro grava) ou pela RPC. O resto: modal da fazenda →
  Perfil da fazenda. Enquanto faltar resposta, o Início mostra "Complete o perfil" (abre o modal na
  seção pelo evento `gestaopec:abrir-perfil`). O resumo da fazenda (relatório e gestor) mostra o perfil.
- Patrimônio tem data e autor de quando foi salvo (trigger de autoria de 0030, colunas novas em
  `patrimonio`): coluna "Salvo em" e linha "Lançado por" — o usuário não digita data.
- `patrimonio.tipo_ativo` só aceita terra | animais | maquinas | instalacoes (CHECK que já existia
  na produção, criado fora das migrations; registrado em 0060). O site escolhe numa lista
  (`TIPOS_ATIVO` em `src/app/(app)/fazenda-types.ts`).

## Importar rebanho por planilha (0045_importar_rebanho.sql)

- Vacas → **Importar planilha** (`/vacas/importar`, produtor/técnico da fazenda). Abas Vacas
  (número, nome, situação, mãe, último parto, bezerro do parto, última cobertura, touro,
  diagnóstico), Bezerros e Leite (só da lactação atual). Modelo .xlsx gerado na própria tela.
- Leitura no navegador (`src/lib/planilha-rebanho.ts`, SheetJS do cdn.sheetjs.com — a versão do
  npm é antiga e vulnerável): só FORMATO (colunas com outros nomes, datas, variações de escrita).
  Regras e gravação no banco: `importar_rebanho(propriedade, dados, modo)` — 'validar' faz tudo e
  desfaz (a prévia é exatamente o que a importação faria), 'importar' é tudo ou nada,
  'importar_ok' grava só as linhas certas. Cada linha num bloco próprio.
- **Sem número do brinco** (0057): vaca/bezerro com Número vazio recebe o próximo número livre (nunca um
  número escrito em outra linha da planilha: as linhas com número entram primeiro; `numerados` na resposta
  lista quem ganhou qual pra anotar). Vaca sem número precisa de Nome. Mãe (Vacas/Bezerros) e vaca do leite
  aceitam número OU nome (`_resolver_vaca`; número vale primeiro; nome por `_nome_chave`, sem
  acento/maiúscula/espaço extra). Nome repetido na fazenda é recusado; nome que já serve a duas vacas (dado
  antigo) pede o número. O bot também aceita o nome desde 0061 (seção "Bot: vaca pelo nome").
- Bezerro do parto só é criado se a planilha informar. `vacas.nome` é opcional; no site aparece
  como "12 · Mimosa" em toda lista e campo de vaca (`rotuloVaca` em `src/app/(app)/vaca-opcao.ts`).

## Bot: vaca pelo nome (0061_bot_vaca_por_nome.sql)

- A IA põe o nome falado em `entidades.nome_vaca` (ou `nome_mae`, "filha da Mimosa") e deixa o número
  nulo. No n8n, depois do "Parsear Resposta IA": "Tem Nome de Vaca?" → "Resolver Vaca pelo Nome (RPC)"
  (`bot_resolver_vacas`, mesma comparação de `_nome_chave`) → "Entidades Resolvidas" (entidades com
  `numero_vaca`/`numero_mae` preenchidos) → "Vaca Achada?" → "Rotear Intencao". Os nós seguintes leem
  `$('Entidades Resolvidas')`, não mais o Parsear.
- Nunca grava por aproximação: nome que não existe ou de duas vacas responde pedindo o número e não
  faz nada. Número falado vale mais que o nome. Bezerro continua só pelo número.
- **Cadastro pelo nome** (0070, "Malu, uma bezerra, filha da Graúna"): no `cadastrar_vaca` o
  `nome_vaca` é o da vaca NOVA — o resolver não procura (`p_intencao`) e `bot_cadastrar_vaca` grava
  (`p_nome`; nome já usado na fazenda é recusado). Filha sem número falado fica com o número da bezerra
  da mãe ainda sem vaca (`_bezerras_sem_vaca`, vale pro site também); duas bezerras → pergunta qual.
- A resposta da consulta de uma vaca com nome sai como "Vaca 1 · Mimosa" (0062: `bot_consultar` troca
  "Vaca N" no texto pronto; os `_rel_vaca_*` não mudaram).
- Respostas de registro também (0066): leite (registrar/corrigir/excluir), cobertura, parto, diagnóstico,
  cadastro e atualização de vaca — sempre que a vaca tem nome, falado ou não. As funções antigas viraram
  `_bot_<nome>_sem_nome` e `bot_<nome>` é um invólucro que passa a resposta por `_bot_resposta_com_nome`.
  **Mudar a regra = mudar a `_sem_nome`**; recriar `bot_<nome>` copiando migration antiga tira o nome.

## Bot: leite de várias vacas na mesma mensagem (0067_bot_varios_leites.sql)

- "vaca 12 deu 10, a 15 deu 12 e a Mimosa 8" (texto, áudio ou mensagens seguidas que o buffer junta):
  a IA devolve `entidades.leites` (um item por lançamento: numero_vaca ou nome_vaca, litros, periodo do
  item só se diferente do geral); data e ordenha ditas uma vez ficam em `entidades.data`/`periodo`.
- "Parsear Resposta IA": lista com um item vira o formato normal (caminho de sempre); com 2+, zera
  numero/nome/litros soltos (vaca solta que não está na lista entra nela). No n8n, a saída
  registrar_leite do "Rotear Intencao" passa por "Vários Leites?" → "Registrar Leites (RPC)"
  (`bot_registrar_leites`) → "Confirmar Leite"; com uma vaca, "Registrar Leite (RPC)" como antes.
- `bot_registrar_leites`: resolve número ou nome (nome de duas vacas é recusado), grava cada uma com
  `_registrar_leite` num bloco próprio — as certas ficam, as erradas voltam listadas com o motivo; uma
  resposta só, vaca por vaca, com total. Teto de 40 por mensagem. Conta uma interação no limite diário.
  Vale só depois de reimportar o workflow no n8n.

## WhatsApp dentro do site — fase 1: banco (0075_bot_fila_agente.sql)

- Plano completo (sai o n8n, entra um agente com ferramentas no site): `deploy/PLANO_AGENTE_SITE.md`.
  Até a troca, o n8n continua atendendo; nada da 0075 é usado por ele.
- Fila no banco (substitui o buffer do Redis): `bot_receber_mensagem` (grava em `bot_mensagens`, agenda
  a resposta em `bot_conversas.responder_em`; mensagem nova empurra; `evolution_id` repetido é ignorado;
  número desconhecido não grava nada; desativado devolve o aviso), `bot_pegar_conversa` (skip locked;
  o `responder_em` vira o fim da trava) e `bot_concluir_conversa(telefone, trava, adiar)` — devolve
  false se chegou mensagem durante a resposta. Usam `clock_timestamp()` (now() fica parado na transação).
- Pro agente: `bot_listar_vacas(telefone, filtro)` (para_secar, aguardando_diagnostico,
  partos_previstos, prenhes, vazias, em_lactacao, secas, novilhas, todas — pela cobertura atual, com
  touro e datas), `bot_buscar_vaca(telefone, texto)` (número, nome exato ou até 3 parecidos por
  `_distancia_edicao`, Levenshtein em plpgsql — o PGlite não tem fuzzystrmatch) e a exclusão em duas
  etapas com pendência em `bot_exclusoes_pendentes` (5 min): `bot_preparar_exclusao` só pergunta;
  `bot_confirmar_exclusao` (chamada pelo código no SIM/NÃO, nunca pela IA) apaga ou cancela.
- Tabelas com RLS e sem policy; funções só da service role. `telefone` dessas tabelas = `_telefone_chave`.

## WhatsApp dentro do site — fase 2: núcleo (src/lib/bot-*.ts)

- Webhook `POST /api/whatsapp/evolution?token=…` (público no `proxy.ts`; confere o token e a instância):
  grava na fila e acorda o worker. Ignora tudo enquanto `BOT_LIGADO` não for `true`; `BOT_SO_TELEFONES`
  restringe o piloto. Ignora `fromMe` sempre (as respostas do bot voltam pelo webhook e virariam laço).
- Worker em `src/instrumentation.ts` → `bot-fila.ts` (estado em globalThis: instrumentation e rotas são
  pacotes separados). `bot-atendimento.ts` atende uma conversa: baixa/transcreve áudio, guarda foto no
  bucket `botijao`, SIM/NÃO de exclusão sem IA (qualquer outra resposta cancela a pendência), foto sem
  legenda, limite diário (uma vez por lote), resposta em áudio se a última mensagem foi áudio, grava a
  saída em `bot_mensagens` e o log em `interacoes_log`; erro → tenta de novo (15 s, 30 s) e na 3ª avisa.
- Sem `OPENAI_API_KEY` (ou com `BOT_ATENDENTE=eco`) o atendente é um ECO (`atendenteEco`), pra testar a fila.

## WhatsApp dentro do site — fase 3: agente (src/lib/bot-agente*.ts)

- `bot-regras.ts`: as regras (vindas do prompt do classificador do n8n) + o contexto da conversa (hoje,
  fazenda, resposta falada, foto disponível). `bot-ferramentas.ts`: as 18 ferramentas (JSON Schema) e a
  intenção que cada uma grava no log (os nomes do n8n, pra aba Agente continuar comparável).
- `bot-agente.ts` (sem rede nem banco): o laço — modelo → ferramentas → modelo, até 8 voltas; erro de
  ferramenta volta como texto pro modelo. Testado com um modelo falso em `tests/bot.test.mjs`.
- `bot-agente-openai.ts`: Responses API da OpenAI por fetch (`IA_MODELO`, padrão gpt-5.4-mini — o gpt-5-mini foi aposentado
  pela OpenAI e deu erro em todo atendimento de 12 a 15/12/2026; store
  false com o raciocínio criptografado) e o executor: cada ferramenta chama uma `bot_*` com o telefone
  DA CONVERSA. Vaca por nome que não bate exato → `bot_buscar_vaca` devolve os parecidos e o agente
  pergunta. Parto sem data é recusado pelo executor (o agente pergunta). Botijão usa a última foto não
  usada da conversa (15 min) e marca `foto_usada`. Nenhuma ferramenta apaga: só `pedir_exclusao`.
- **Nunca repetir um atendimento que já gravou**: se a IA cai depois de uma ferramenta de registro, ou o
  WhatsApp não aceita a resposta, a conversa encerra com o resumo do que foi gravado (`resumoDasChamadas`)
  em vez de voltar pra fila — senão uma despesa, que não é recusada quando repete, entraria em dobro.
- Envio por `bot-whatsapp.ts` (`WHATSAPP_PROVEDOR`, hoje só `evolution`): a API oficial da Meta entra ali.
- **Tempo de resposta** (08/12/2026, 15–24 s na estreia): espera de 4 s pra juntar mensagens
  (`ESPERA_S`), raciocínio `IA_RACIOCINIO` (padrão `low`; o 5.4-mini recusa `minimal`, o mais rápido
  nele é `none`) e consulta pronta direto —
  se na 1ª volta o modelo pede UMA consulta de texto pronto (consultar_vaca, relatorio,
  consultar_financeiro) e ela dá certo, o texto do banco vai pro produtor sem a 2ª volta (`passarDireto`;
  pergunta por áudio pede a versão curta do banco). Registros sempre voltam pro modelo (pode haver passo
  seguinte, ex.: cadastrar e depois registrar o parto). Resposta antiga do bot com mais de 300 letras entra no
  histórico só com o começo (`encurtarResposta`): com ela inteira, o modelo copiava o relatório anterior em
  vez de consultar (lento e com dado velho).
- Ensaio com IA de verdade: `node scripts/ensaio-bot.mjs --telefone <Fazenda Teste> --grava` (precisa de
  um site rodando com a fila e a chave, no mesmo banco); mostra resposta e ferramentas de cada caso.
- O simulador do gestor saiu (15/12/2026, trocado pela aba Conversas). O ensaio ainda usa remoteJid
  `simulador:<telefone>`: nada sai pelo WhatsApp, mas o que for registrado grava de verdade e conta no
  limite da fazenda; a conversa aparece em Conversas marcada "ensaio".
- Variáveis no Coolify: `OPENAI_API_KEY`, `EVOLUTION_URL`, `EVOLUTION_APIKEY`, `EVOLUTION_INSTANCIA`,
  `WHATSAPP_WEBHOOK_TOKEN`, `BOT_LIGADO`, `BOT_SO_TELEFONES`, `BOT_FILA`. A 0075 precisa estar no banco
  antes do deploy (sem ela o worker só registra o erro no log).

## Aba Agente do gestor: Conversas e Perguntas (0076_conversas_humano_perguntas.sql)

- Abas Engajamento (a tela antiga) · Conversas · Perguntas (`src/app/gestor/agente/`).
- **Conversas**: lista e lê `bot_mensagens` (`gestor_listar_conversas`, `gestor_ler_conversa`). O gestor
  ASSUME a conversa (`gestor_assumir_conversa`) ou responde direto (assume antes de enviar, envia pela
  Evolution, grava com `gestor_gravar_resposta` — saída com `autor_id`). Assumida = `bot_conversas.humano_ate`
  (2 h desde a última mensagem do gestor; "Devolver ao agente" zera): `bot_pegar_conversa` pula a conversa.
  A mensagem do produtor que chega na pausa fica na fila; acabada a pausa sem resposta, o agente responde.
  A resposta do gestor fecha o lote (o agente não responde de novo o que ele já respondeu) e entra no
  histórico que o agente lê. Não grava em `interacoes_log` (não é atendimento do agente).
- Lista (0077): também os números ATIVOS que nunca falaram com o agente do site (`tem_conversa=false`,
  seção "Ainda não falaram", com o último uso do WhatsApp em `interacoes_log`, que inclui a época do
  n8n); filtros Todas / Sem resposta / Com gestor / Ainda não falaram. Quem não escreveu não recebe
  mensagem pelo painel (iniciar conversa arrisca bloquear o número).
- **Perguntas** (`src/lib/gestor-perguntas.ts`): a IA (mesma chave; `IA_MODELO_PERGUNTAS`,
  `IA_RACIOCINIO_PERGUNTAS`, padrão "low") recebe o mapa do schema (`gestor_esquema_banco`) e roda SELECTs
  por `gestor_consultar_banco`, com a SESSÃO do gestor (tempo limite do papel authenticated). A função
  deixa a transação somente leitura antes de executar (nenhuma escrita passa, nem dentro de outra função),
  aceita um SELECT/WITH só, recusa schemas do Supabase (auth, storage, vault...) e funções que leem por
  texto (query_to_xml, regclass, ts_stat...), devolve até 200 linhas. Testes em `tests/banco.test.mjs`.
  Regra de negócio nova que a IA precise saber vai no texto REGRAS de gestor-perguntas.ts.

## Cobertura atual (0038_cobertura_atual.sql)

- "Pra secar", "partos previstos" e "aguardando diagnóstico" usam só a **cobertura atual** de cada
  vaca: a mais recente da lactação atual (data >= parto ativo; sem parto, todas), ignorando a que
  já virou parto. Banco: view `coberturas_atuais` (bot, lembretes, alertas do gestor). Site:
  `coberturaAtualPorVaca` em `src/lib/indicadores.ts` (Início e resumo da fazenda). Positiva de
  antes do parto atual, sem vínculo, é gestação que já terminou — não vira "secagem atrasada".
- **Diagnóstico** (0051, `_diagnosticar_cobertura_atual`, bot e Lançar no campo): vai só na cobertura
  atual. Sem ela (a última já virou parto), recusa e pede a cobertura nova; positivo com parto previsto
  (cobertura + 283) já no passado também é recusado. Antes gravava na cobertura mais recente da vaca,
  mesmo de lactação anterior (vaca 10 da Fazenda Teste, 15/10/2026).
- **Datas do ciclo** (0052, em `_registrar_cobertura`/`_registrar_parto` — site, bot e campo):
  cobertura no futuro, antes do parto ativo ou em vaca prenhe (cobertura atual positiva) é recusada;
  parto no futuro ou não posterior ao parto ativo é recusado; o parto só liga cobertura positiva
  depois do parto anterior e com 240 a 310 dias de gestação (fora disso fica sem cobertura, e o bot
  avisa). A importação de planilha grava direto e tem as próprias conferências (0045).
- **Cobertura que não segurou pelo WhatsApp** (0072): "não segurou / repetiu cio / voltou ao cio"
  com cobertura nova na mesma mensagem → a IA marca `anterior_nao_segurou` e a regra (em
  `_bot_registrar_cobertura_sem_nome`) negativa a cobertura atual (positiva ou pendente) e grava a nova
  na mesma transação; sem cobertura nova → `diagnosticar_prenhez` negativo. Cobertura repetida (mesma
  data) também é recusada ali. O nó JavaScript "Validar Cobertura" (e os de busca antes dele) saiu do
  workflow: recusava "vaca prenhe" sem dizer como sair (vaca 2, 26/11/2026).
- **Vaca fora do cadastro pelo WhatsApp** (0073): a recusa "Não encontrei a vaca N no cadastro" de
  qualquer função do bot ganha, em `_bot_resposta_com_nome`, o caminho do cadastro ("cadastra a vaca
  N", depois parto e coberturas). Os nós do n8n que conferiam a vaca antes do parto ("Buscar Vaca
  (Parto)", "If1", "Code in JavaScript1") saíram: o parto vai direto pra `bot_registrar_parto`.
  Nenhum ramo do workflow confere vaca no n8n — a regra é do banco.

## Leite da lactação e parto duplicado (0039)

- Indicadores (site e bot) contam o leite DA VACA com data entre o parto ativo e hoje — não pelo
  `controle_leite.parto_id`, que em dado antigo aponta pro parto anterior (o bot antes da 0022
  fechava a lactação só com ativa=false, sem arquivar; esses partos inativos continuam em `partos`).
- Trigger `partos_recusar_duplicado`: parto a menos de 240 dias de outro da mesma vaca (partos ou
  partos_historico) é recusado — vale pra site, bot e campo.

## Gestor: gestores, planilhas e fazenda própria (0037_gestores.sql)

- Aba "Acessos" (`/gestor/tecnicos`): seção "Gestores do programa" — `listar_gestores`,
  `adicionar_gestor` (por e-mail de conta existente), `remover_gestor` (nunca deixa zero gestores).
  Só gestor executa.
- Gestor que também tem vínculo com fazenda usa o site normalmente; o layout de (app) só manda pro
  /gestor quem não tem fazenda. Botões "Painel do gestor" / "Minha fazenda" alternam.
- Planilhas (Visão Geral → Exportar): `GET /gestor/exportar/{fazendas|leite|financeiro|doses}`.
  Route handler não passa pelo layout de /gestor: checa `isGestor()` na própria rota. CSV pelo
  `src/lib/csv.ts` (BOM, ";", vírgula decimal, datas dd/mm/aaaa) — mesmo formato que o Excel em
  português abre direto.

## Bot: doses, lembretes e bezerra→vaca (0036_bot_acoes.sql)

- "Quantas doses eu tenho?" → `consultar_relatorio` com `tipo_relatorio='doses'` → `_rel_doses`
  (saldo por touro + entregas esperando confirmação).
- Intenção `outras_acoes` (saída própria no "Rotear Intencao" → nó "Outra Ação (RPC)" →
  `bot_acao`) com `entidades.acao`: `confirmar_doses` (entregas pendentes, só do touro falado se
  disser), `ligar_lembretes`/`desligar_lembretes`, `promover_bezerro` (`numero_bezerro`).
  `_promover_bezerro` é a regra única (site chama via `promover_bezerro`, com checagem de acesso).
- O nó "Parsear Resposta IA" monta as entidades campo a campo e só aceita intenções de
  `INTENCOES_VALIDAS` (o resto vira "outro"): entidade ou intenção nova no prompt precisa ser
  acrescentada lá também (outras_acoes ficou de fora até 2026-10-11).

## Relatórios do bot (0027_bot_relatorios.sql)

- Consultas do WhatsApp (`consultar_vaca`, `consultar_relatorio`, `consultar_financeiro`) vão
  todas pro nó "Consultar (RPC)" → `bot_consultar`, que escolhe o relatório e devolve o texto
  pronto (versão curta, sem formatação, quando a pergunta veio por áudio). Nada mais é baixado e
  filtrado no n8n.
- Indicadores por `_indicadores_lactacao(parto_id)` — mesma regra de `src/lib/indicadores.ts`
  (média dos dias pesados). Site e bot mostram os mesmos números.
- Roteamento: financeiro → `_rel_financeiro`; `cadastro` → censo; com número de vaca →
  `reprodutivo`, `leite` ou os dois (`geral`/sem tipo); sem número → `reprodutivo` (rebanho),
  `geral` (produção + reprodução) ou produção. Período: "hoje", "mês" (financeiro),
  `periodo_dias`, senão mês atual + passado (`_periodo_consulta`).

## Uso sem internet (pesagem do dia)

- `public/sw.js` (service worker, registrado por `RegistrarOffline` no layout do app): guarda os
  arquivos do site e a tela `/leite/pesagem` (busca na rede quando dá; sem rede, a última cópia).
  Ao abrir o site com internet, pede pra guardar a pesagem (no máx. a cada 10 min). Outras telas
  sem rede mostram uma página com atalho pra pesagem. Nunca guarda o redirecionamento pro /login;
  a tela de login manda "limpar" (as cópias têm dados da fazenda).
- Sem sinal, a pesagem vai pra fila do celular (`src/lib/fila-offline.ts`, localStorage) e é
  enviada sozinha quando a internet volta (ou no botão "Enviar agora"). O envio — com ou sem
  internet — é pelo endereço fixo `POST /api/pesagem` (não por Server Action, cujo id muda a cada
  deploy). Reenviar é seguro: `registrar_pesagem` corrige a mesma ordenha. 401 = sessão expirada →
  fica na fila; recusada pelo servidor → sai da fila mostrando o erro.
- `/campo` ("Lançar no campo", 0035): cobertura, parto e diagnóstico, também offline (fila
  `src/lib/fila-campo.ts` → `POST /api/campo` → `registrar_lancamento_campo`). Como cobertura e
  parto NÃO são idempotentes, cada lançamento leva um id gerado no celular; `lancamentos_campo`
  guarda id + resultado e o reenvio do mesmo id só devolve o resultado, sem lançar de novo.
  Regras: as mesmas `_registrar_cobertura`/`_registrar_parto` de 0022; diagnóstico na cobertura
  mais recente. Recusa de regra volta `{ok:false}` e fica no histórico do celular com o motivo.
- O proxy de autenticação não intercepta `sw.js` nem `manifest.json`.
- Mudou o comportamento do service worker? Troque o sufixo `-v1` dos nomes de cache em `sw.js`.

## Pesagem do dia (0026_pesagem.sql)

- `/leite/pesagem`: todas as vacas com parto ativo numa lista, por data + ordenha (obrigatória).
  `registrar_pesagem` grava em lote com a regra de `_registrar_leite`; vaca que já tem lançamento
  na mesma data/ordenha tem o valor corrigido (não duplica); item vazio é ignorado (nunca apaga);
  erro numa vaca volta na lista de erros sem impedir as outras.

## Bot usando as funções do banco (0022_bot_registro.sql)

- Cobertura e parto pelo WhatsApp passam por `bot_registrar_cobertura`/`bot_registrar_parto`
  (nós HTTP "Registrar Cobertura (RPC)" e "Registrar Parto (RPC)" no workflow), que identificam a
  fazenda pelo telefone e chamam as mesmas funções internas do site (`_registrar_cobertura`,
  `_registrar_parto`). Só a service role executa. Devolvem `{ok, mensagem}` — nunca erro.
- O touro falado é procurado no catálogo por nome ou código (sem acento/maiúscula/espaço); se a
  fazenda tem saldo desse touro, a cobertura gasta dose do programa.
- Nó "Registrar Interação (Log)" grava toda resposta em `interacoes_log` (ramo paralelo, não
  bloqueia a resposta). Intenção `confirmacao_exclusao` = resposta SIM/NÃO de exclusão.
- Os nós de envio (Evolution) respondem pro remoteJid do webhook — antes era um número fixo.
- A URL do Supabase está escrita nos nós HTTP (https://zlgtkcdscwzxgnltodhb.supabase.co).

## Infra do bot (não afeta schema, mas relevante pra UX se o site replicar)

- **Buffer/debounce de mensagens via Redis**: mensagens rápidas em sequência do mesmo telefone são
  concatenadas (chave `buffer:<telefone>`, TTL 120s) e só processadas pela IA depois de um período
  de silêncio, evitando disparar uma chamada de IA por mensagem individual numa rajada.
  Silêncio = 8 s no n8n ("Aguardar Mensagens", 08/12/2026; era 1 s); no site, 4 s (ESPERA_S do webhook). **"Buffer - Limpar" tem que ficar ACIMA
  do "Checar Pendência Delete"** e "Salvar Flag Áudio" acima do "Buffer - Ler Existente" (executionOrder
  v1: ramo mais alto roda primeiro e inteiro). Abaixo, o buffer só era limpo depois da resposta da IA e
  a mensagem que chegava nesse meio-tempo reprocessava todas as anteriores (Fazenda Sousa, 27/11/2026:
  4 respostas, "já existe lançamento" do leite que o próprio bot tinha acabado de gravar); e a flag de
  áudio lida era a da mensagem anterior.
- **Áudio**: mensagens de voz do WhatsApp são transcritas via Whisper (`whisper-1`, `language: pt`)
  antes de entrar no mesmo pipeline de texto.
- **Confirmação de delete via Redis, não via LLM**: quando existe uma exclusão pendente
  (`pendente_delete:<telefone>`, TTL 300s), a resposta do usuário (SIM/NAO) é interpretada por
  regex simples, **pulando completamente o classificador de IA** nesse turno.
- Modelo do classificador de intenção: `gpt-5-mini`, com memória de conversa em Redis
  (`sessionKey`=telefone, janela de 15 mensagens).

## Manual do usuário

- Documento editável (Claude Docs): **Manual do Gestão Pec** — https://claude.ai/artifact/KAkEWftR1gbE3YD5nBprxy
  (22 capítulos em 5 partes: produtor, técnico e gestor). Falta só a imagem 11 (print do WhatsApp).
- Imagens: `node scripts/capturas-manual.mjs [nn ...]` (Playwright) gera as telas em `capturas-manual/`
  (ignorada pelo git). Contas e senhas em `.env.capturas` (ignorado; ver o topo do script). Só abre telas
  e preenche formulários — nunca salva, confirma nem exclui nada.
- Usa a "Fazenda Teste" da produção; os dados de exemplo dela vêm de
  `supabase/homologacao/dados_manual_fazenda_teste.sql` (rodar no SQL Editor; não duplica se rodar de novo).
- Rede que bloqueia o domínio: `npx next dev -p 3100` com `.env.local` e `CAPTURAS_URL=http://localhost:3100`
  (o script esconde o selo do Next). O `next dev` reescreve o `AGENTS.md` — desfazer antes do commit.

## Onde ver a lógica completa hoje

O workflow n8n exportado (`fazenda-leite-multiagentes.json`, na raiz do projeto) tem a lógica
completa e mais recente do bot, incluindo o texto exato dos prompts do classificador de intenção.
Vale ler antes de portar qualquer regra pro site, porque o JSON é a fonte de verdade mais
atualizada — este documento é um resumo (última conferência linha-a-linha contra o JSON:
2026-07-16), pode ficar desatualizado se o bot mudar depois.
