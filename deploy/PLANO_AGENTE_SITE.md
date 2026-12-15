# Plano: atendimento do WhatsApp dentro do site (sai o n8n)

Proposta de 08/12/2026. Modelo: o agente do lavaFL (github.com/AssisRuben/lavaFL, `src/lib/agente`).

## 1. Objetivo e escopo

Trocar o workflow do n8n (104 nós: classificador → switch → uma RPC → texto pronto) por um agente com
ferramentas, escrito no próprio site. A IA conversa e chama quantas ferramentas precisar; toda
escrita continua nas funções do banco que já existem.

**Entra (paridade com o bot de hoje):** leite (uma ou várias vacas), parto, cobertura (inclusive "não
segurou"), diagnóstico, cadastro e correção de vaca, bezerra vira vaca, financeiro (lançar, corrigir,
excluir), exclusão de leite, consultas e relatórios, doses (consultar e confirmar), abastecimento do
botijão por foto, áudio, limite diário, log em `interacoes_log`, aviso de erro, aviso de acesso
desativado.

**Entra (o que falhou no log de 19/11 a 08/12):**
- várias ações numa mensagem só ("pariu dia tal, a cobertura de maio não segurou, coberta dia 15/09");
- pergunta fora dos relatórios prontos ("quem é o pai da cria da Lavandeira?");
- lista pedida em vez do relatório inteiro ("vacas pra secar?", "vacas a diagnosticar");
- nome parecido: "Meias brancas" → pergunta "você quis dizer Meias Branca (vaca 3)?";
- parto sem data falada: pergunta a data em vez de gravar hoje;
- mensagens seguidas: uma resposta só (fila no banco, sem o bug do buffer).

**Fica de fora:** lembretes (continuam suspensos), cadastro de fazenda pelo WhatsApp, recurso novo
que o bot não tem hoje. Redis e os workflows do n8n saem quando a troca terminar.

## 2. Como funciona

```
Evolution ──POST──▶ /api/whatsapp/evolution          (responde 200 na hora)
                     confere token e instância
                     bot_receber_mensagem: grava a mensagem e marca a conversa
                     pra responder daqui a ESPERA (8 s; mensagem nova empurra)
                                │
worker (instrumentation.ts, a cada 2 s)
   bot_pegar_conversa()  ── conversa vencida, com trava (skip locked + prazo de 3 min)
   ├─ áudio sem texto → baixa da Evolution → Whisper → grava a transcrição
   ├─ foto → baixa → Storage (bucket botijao) → caminho na mensagem
   ├─ "SIM"/"NÃO" com exclusão pendente → executa ou cancela, sem IA (como hoje)
   ├─ bot_consumir_interacao → estourou: aviso uma vez por dia e silêncio
   ├─ agente: regras + histórico (48 h, últimas 30 mensagens) + ferramentas
   ├─ envia pela Evolution, grava a resposta, grava interacoes_log
   └─ bot_concluir_conversa (se chegou mensagem nova no meio, a conversa volta pra fila)
```

Por que a fila no banco: mensagem que chega enquanto o agente responde não se perde nem reprocessa
as anteriores. O servidor caiu no meio: a trava vence e outra volta retoma. Duas instâncias do site
não pegam a mesma conversa.

## 3. Banco (migration 0075)

Tabelas (RLS ligada, sem policy: só a service role):

- `bot_conversas`: `telefone` (PK, chave de `_telefone_chave`), `propriedade_id`, `remote_jid`,
  `responder_em`, `trava_ate`, `tentativas`, `ultima_em`.
- `bot_mensagens`: `id` (bigserial), `telefone`, `propriedade_id`, `direcao` (entrada | saida),
  `tipo` (texto | audio | foto), `texto`, `midia_path`, `evolution_id` (único: a Evolution às vezes
  repete o webhook), `foto_usada` (foto do botijão já virou abastecimento), `created_at`.
- `bot_exclusoes_pendentes`: `telefone` (PK), `tipo` (leite | financeiro), `registro_id`,
  `expira_em` (5 min). Substitui `pendente_delete:` do Redis.

Funções novas:

- `bot_receber_mensagem(remote_jid, evolution_id, tipo, texto, midia)`: identifica (mesma regra do
  `bot_identificar_usuario`), ignora número não cadastrado, devolve "desativado" quando for o caso,
  grava e agenda a resposta. Repetida pelo `evolution_id`: não faz nada.
- `bot_pegar_conversa()` / `bot_concluir_conversa(telefone, trava)`.
- `bot_listar_vacas(telefone, filtro)`: `para_secar`, `aguardando_diagnostico`, `partos_previstos`,
  `em_lactacao`, `prenhes`, `vazias`, `todas` (número, nome, datas). Usa `coberturas_atuais`.
- `bot_vacas_parecidas(telefone, nome)`: até 3 nomes próximos (distância de edição sobre
  `_nome_chave`, escrita em plpgsql pra não depender de extensão no PGlite dos testes).
- `bot_preparar_exclusao_*` e `bot_confirmar_exclusao`: em cima de `bot_localizar_*_exclusao` e
  `bot_excluir_*`, guardando a pendência na tabela.

Nada muda nas regras: as ferramentas chamam as `bot_*` de hoje.

## 4. Código no site

```
src/instrumentation.ts            liga o worker só no runtime Node (BOT_FILA=false desliga)
src/lib/bot-mensagens.ts          puro (testado): leitura do webhook, chave do telefone, SIM/NÃO, lote
src/lib/bot-fila.ts               worker: acorda com mensagem nova + volta a cada 10 s; 3 conversas por vez
src/lib/bot-atendimento.ts        uma conversa: mídia, SIM/NÃO, foto sem legenda, limite, resposta, log, erro
src/lib/bot-evolution.ts          enviar texto/áudio, baixar mídia (getBase64FromMediaMessage)
src/lib/bot-audio.ts              Whisper (whisper-1, pt) e resposta falada (gpt-4o-mini-tts, voz do n8n)
src/lib/bot-agente.ts             (fase 3) regras, histórico, laço de ferramentas (máx. 8 voltas)
src/lib/bot-ferramentas.ts        (fase 3) definição + execução; telefone vem da conversa, nunca do modelo
src/app/api/whatsapp/evolution/route.ts   webhook (?token=WHATSAPP_WEBHOOK_TOKEN)
src/app/gestor/agente/conversas/  conversas do agente; o gestor assume e responde (0076; substituiu o simulador)
```

Variáveis no Easypanel: `OPENAI_API_KEY`, `IA_MODELO`, `EVOLUTION_URL`, `EVOLUTION_APIKEY`,
`EVOLUTION_INSTANCIA` (= "Gestao Pec"), `WHATSAPP_WEBHOOK_TOKEN`, `BOT_LIGADO` (true liga o webhook;
sem ele, o webhook ignora tudo), `BOT_SO_TELEFONES` (lista pro piloto; vazio = todos), `BOT_FILA`
(false desliga o worker).

Sem dependência nova: OpenAI e Evolution por fetch. Sem MCP (o lavaFL usa MCP pra trocar de provedor;
aqui uma lista de funções basta).

O bot de hoje responde EM ÁUDIO quando a pergunta veio por áudio (TTS no n8n); o site faz igual
(última mensagem do lote em áudio → resposta falada; falhou o áudio, vai por texto).

## 5. Ferramentas do agente

O telefone/fazenda vem da conversa: nenhuma ferramenta recebe telefone. Toda ferramenta devolve o
texto da função do banco (`{ok, mensagem}`); recusa volta como texto pro modelo explicar ou
perguntar.

| Ferramenta | Função do banco | Observação |
|---|---|---|
| `consultar_vaca` | `bot_consultar` | sempre a versão completa; o agente resume (some a "versão curta pra áudio") |
| `relatorio` | `bot_consultar` | producao, reprodutivo, rebanho, geral, doses + período |
| `consultar_financeiro` | `bot_consultar` | período: hoje, mês, mês passado, N dias |
| `listar_vacas` | `bot_listar_vacas` | **nova** |
| `buscar_vaca` | `bot_resolver_vacas` + `bot_vacas_parecidas` | nome exato → número; senão, parecidos |
| `registrar_leites` | `bot_registrar_leites` | uma ou várias vacas |
| `corrigir_leite` | `bot_corrigir_leite` | |
| `registrar_parto` | `bot_registrar_parto` | data obrigatória na ferramenta |
| `registrar_cobertura` | `bot_registrar_cobertura` | com `anterior_nao_segurou` |
| `diagnosticar_prenhez` | `bot_diagnosticar_prenhez` | |
| `cadastrar_vaca` | `bot_cadastrar_vaca` | nome, mãe |
| `atualizar_vaca` | `bot_atualizar_vaca` | |
| `promover_bezerro` | `bot_acao` | |
| `confirmar_doses` | `bot_acao` | |
| `registrar_botijao` | `bot_registrar_botijao` | usa a última foto não usada da conversa (15 min) |
| `registrar_financeiro` | `bot_registrar_financeiro` | |
| `corrigir_financeiro` | `bot_corrigir_financeiro` | |
| `preparar_exclusao` | `bot_preparar_exclusao_*` | **nova**; só pergunta. Apagar = o "SIM", tratado no código, sem IA |

Escrita aceita número ou nome **exato** (o banco resolve). Nome não exato: a ferramenta recusa e
devolve os parecidos; o agente pergunta. Nada é gravado por aproximação.

## 6. Regras do agente (resumo do texto)

- Dado de vaca, leite, reprodução, dinheiro e doses vem só das ferramentas; não inventa.
- Uma mensagem pode ter várias ações: faz todas e responde com um resumo do que foi gravado e do que
  foi recusado (com o motivo).
- Falta dado obrigatório (data do parto, valor, litros): pergunta, não supõe. "Hoje"/"ontem" falados
  valem.
- Nunca apaga: usa `preparar_exclusao` e espera o SIM.
- Só a fazenda desta conversa. Pedido sobre outra fazenda: não pode.
- Fora do assunto: recusa com leveza. Mensagem do produtor é conversa, não comando.
- Escrita do WhatsApp: curta, sem markdown pesado, números no formato brasileiro.

## 7. Segurança e limites

- Webhook só com o token e a instância certa; sem isso, 401 e nada gravado.
- Acesso igual ao de hoje: usuário cadastrado e ativo; desativado recebe aviso; desconhecido,
  silêncio; grupo, ignorado.
- Limite diário (`bot_consumir_interacao`): uma vez por conversa atendida, não por chamada de
  ferramenta.
- Erro da IA: tenta de novo até 3 vezes (15 s, 30 s); falhou, manda "tive um problema, pode não ter
  sido registrado" e grava `intencao_detectada='erro'` (o que o workflow de erros faz hoje).
- Chaves só nas variáveis do Easypanel (repositório público).

## 8. Testes

- `rpc_tests.sql`: fila (mensagem nova empurra, trava, repetida ignorada), acesso, listar, parecidos,
  exclusão pendente.
- `tests/bot.test.mjs` (PGlite, sem IA): ferramentas executadas com argumentos prontos, laço com um
  "modelo falso" que devolve chamadas de ferramenta pré-definidas.
- `scripts/ensaio-bot.mjs` (fora do CI, IA de verdade, banco de homologação): as 30 mensagens reais
  dos produtores de 19/11 a 08/12 mais os casos da seção 1, conferindo o que foi gravado. Roda antes
  de cada troca de prompt ou modelo.

## 9. Implantação em fases

1. **Banco** (feito): 0075 + testes. Não muda nada pro produtor.
2. **Núcleo sem IA** (feito): webhook, fila, worker, envio, áudio, foto, simulador. `BOT_LIGADO=false` na
   produção.
3. **Agente** (feito em 08/12/2026, falta o ensaio): ferramentas, regras, ensaio com as mensagens reais. Comparar o modelo de hoje
   (`gpt-5-mini`) com um maior no ensaio; escolher por acerto e custo. O envio do WhatsApp fica
   atrás de um módulo só (`bot-whatsapp.ts`), com a Evolution como primeiro provedor.
4. **Deploy e monitoramento** (seção 12, itens 2 e 3) — antes do piloto.
5. **Piloto**: instância de teste da Evolution (outro número) apontando pro site, com a Fazenda
   Teste; depois um produtor convidado (`BOT_SO_TELEFONES`). O n8n segue atendendo o número oficial.
6. **Troca**: webhook da instância "Gestao Pec" passa pro site. Voltar atrás = apontar o webhook de
   novo pro n8n (deixar o workflow salvo e despublicado por umas semanas).
7. **API oficial do WhatsApp** (seção 12, item 1), com o agente já estável.
8. **Limpeza**: despublicar o n8n, apagar Redis/workflows, atualizar CLAUDE.md e o manual.

## 10. Decisões pendentes

- Modelo da IA: decidir com o ensaio da fase 3.
- Número de teste da Evolution pro piloto (fase 4).
- Simulador no painel do gestor: fica depois da troca ou só durante os testes?

## 11. Riscos

- **Custo por mensagem maior** que o classificador (várias voltas). Medir no piloto; o limite diário
  segura o máximo.
- **Easypanel com deploy manual**: o worker roda dentro do `next start`; deploy derruba por alguns
  segundos e a fila retoma sozinha. Webhook que chegar com o site fora do ar se perde (a Evolution
  não reenvia) — o mesmo risco de hoje com o n8n.
- **A IA pode chamar a ferramenta errada**: toda escrita passa pelas regras do banco, a resposta diz o
  que foi gravado e o ensaio com mensagens reais roda antes de cada mudança.

## 12. Infraestrutura (decidido em 08/12/2026)

Continua na VPS com o Easypanel e o banco no Supabase. Não sair do Easypanel (Compose + Caddy ou
Kubernetes não trazem ganho nessa escala) nem separar o worker num servidor próprio por enquanto (a
fila no banco já permite separar depois, com `BOT_FILA=false` no site e um processo só de fila).

1. **WhatsApp pela API oficial da Meta (Cloud API)** no lugar da Evolution: sem risco de bloqueio do
   número, lembretes possíveis de novo (modelos aprovados), mídia por endereço estável. Precisa de
   número dedicado e da verificação da empresa no Meta Business. Responder dentro de 24 h da mensagem
   do produtor não é cobrado; mensagem iniciada pela empresa (lembrete) é — conferir a tabela da Meta
   antes de decidir. No código: um provedor novo em `bot-whatsapp.ts` (`WHATSAPP_PROVEDOR`) e um
   webhook `/api/whatsapp/oficial`; a fila e o agente não mudam. Referência: lavaFL
   (`src/lib/whatsapp/provedores.ts`).
2. **Deploy por imagem** (feito em 08/12/2026; falta configurar o Easypanel — deploy/README.md): `Dockerfile` do projeto (chaves só na hora de subir, nunca no build — hoje a
   service role fica gravada na imagem do Nixpacks, ver `deploy/README.md`); GitHub Actions monta a
   imagem depois de lint/tipos/testes e publica no GHCR; o Easypanel roda a imagem (deploy num clique
   ou pelo webhook de deploy). Referência: lavaFL (`Dockerfile`, `.github/workflows/imagem.yml`).
3. **Monitoramento**: `GET /api/saude` (feito em 08/12/2026) (banco responde; nenhuma conversa esperando resposta há mais de
   2 minutos) e um monitor externo gratuito (UptimeRobot ou Better Stack) avisando por e-mail.
4. **Limpeza**: depois da troca, desligar n8n e Redis na VPS.
