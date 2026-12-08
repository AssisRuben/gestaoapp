-- Atendimento do WhatsApp dentro do site (fase 1 de deploy/PLANO_AGENTE_SITE.md).
--
-- O n8n juntava as mensagens num buffer do Redis e tinha a ordem dos ramos decidida pela posição
-- dos nós na tela: o buffer só era limpo depois da resposta da IA e a mensagem que chegava nesse
-- meio-tempo reprocessava as anteriores (Fazenda Sousa, 27/11/2026). Aqui a fila fica no banco:
--
-- * bot_receber_mensagem grava a mensagem e marca a conversa pra responder daqui a alguns
--   segundos; mensagem nova empurra o horário (uma resposta pra várias mensagens seguidas);
-- * bot_pegar_conversa entrega uma conversa vencida com trava (skip locked): duas voltas do worker
--   nunca pegam a mesma, e se o servidor cair a trava vence e outra volta retoma;
-- * bot_concluir_conversa só encerra se nada chegou durante a resposta (senão continua na fila).
--
-- E as funções que o agente usa e que o bot de hoje não tinha: lista de vacas por situação, nomes
-- parecidos ("Meias brancas" → Meias Branca) e a exclusão com a pendência no banco (era no Redis).
-- As regras de escrita continuam nas bot_* de antes.
--
-- Tudo aqui é só da service role (o site, no servidor). Usa clock_timestamp(), não now(): a fila
-- compara horários entre chamadas, e now() fica parado dentro de uma transação.

-- ============================================================
-- 1. Tabelas
-- ============================================================

create table if not exists bot_conversas (
  telefone text primary key,                 -- _telefone_chave (sem o nono dígito)
  propriedade_id uuid references propriedades(id) on delete cascade,
  remote_jid text not null,                  -- como a Evolution mandou: é pra onde a resposta vai
  responder_em timestamptz,                  -- null = nada a responder
  tentativas integer not null default 0,
  ultima_em timestamptz not null default now()
);

create index if not exists idx_bot_conversas_responder on bot_conversas (responder_em)
  where responder_em is not null;

create table if not exists bot_mensagens (
  id bigserial primary key,
  telefone text not null,
  propriedade_id uuid references propriedades(id) on delete cascade,
  direcao text not null check (direcao in ('entrada', 'saida')),
  tipo text not null default 'texto' check (tipo in ('texto', 'audio', 'foto')),
  texto text,                                -- áudio: a transcrição; foto: a legenda
  midia_pendente boolean not null default false, -- áudio sem transcrição / foto ainda não baixada
  midia_path text,                           -- foto guardada no Storage (bucket botijao)
  foto_usada boolean not null default false, -- a foto já virou um abastecimento
  evolution_id text,                         -- id da mensagem no WhatsApp: a Evolution repete webhook
  created_at timestamptz not null default now()
);

create unique index if not exists idx_bot_mensagens_evolution on bot_mensagens (evolution_id)
  where evolution_id is not null;
create index if not exists idx_bot_mensagens_telefone on bot_mensagens (telefone, id desc);

create table if not exists bot_exclusoes_pendentes (
  telefone text primary key,
  tipo text not null check (tipo in ('leite', 'financeiro')),
  registro_id uuid not null,
  expira_em timestamptz not null
);

alter table bot_conversas enable row level security;
alter table bot_mensagens enable row level security;
alter table bot_exclusoes_pendentes enable row level security;

-- ============================================================
-- 2. Fila
-- ============================================================

-- Chamada pelo webhook. Devolve a situação pra o site decidir: 'ok' (gravada e agendada),
-- 'repetida' (a Evolution mandou o mesmo webhook de novo), 'desativado' (o site avisa) ou
-- 'desconhecido' (número não cadastrado: silêncio, nada gravado — a instância pode ser um número
-- pessoal). A mesma regra do bot_identificar_usuario: usuário ativo tem prioridade.
create or replace function bot_receber_mensagem(
  p_remote_jid text,
  p_evolution_id text,
  p_tipo text,
  p_texto text,
  p_espera_segundos integer default 8
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_chave text := _telefone_chave(p_remote_jid);
  v_usuario usuarios_whatsapp;
  v_id bigint;
  v_tipo text := coalesce(nullif(p_tipo, ''), 'texto');
begin
  if v_chave is null or v_chave = '' then
    return jsonb_build_object('situacao', 'desconhecido');
  end if;

  select * into v_usuario from usuarios_whatsapp
  where _telefone_chave(telefone) = v_chave
  order by ativo desc, created_at
  limit 1;

  if not found then
    return jsonb_build_object('situacao', 'desconhecido');
  end if;
  if not v_usuario.ativo then
    return jsonb_build_object('situacao', 'desativado', 'mensagem',
      'Seu acesso está desativado no momento. Entre em contato com o técnico responsável pela sua propriedade.');
  end if;

  if v_tipo not in ('texto', 'audio', 'foto') then
    raise exception 'tipo de mensagem inválido: %', v_tipo;
  end if;

  insert into bot_mensagens (telefone, propriedade_id, direcao, tipo, texto, midia_pendente, evolution_id)
  values (v_chave, v_usuario.propriedade_id, 'entrada', v_tipo, nullif(trim(coalesce(p_texto, '')), ''),
          v_tipo in ('audio', 'foto'), nullif(p_evolution_id, ''))
  on conflict (evolution_id) where evolution_id is not null do nothing
  returning id into v_id;

  if v_id is null then
    return jsonb_build_object('situacao', 'repetida');
  end if;

  insert into bot_conversas (telefone, propriedade_id, remote_jid, responder_em, tentativas, ultima_em)
  values (v_chave, v_usuario.propriedade_id, p_remote_jid,
          clock_timestamp() + make_interval(secs => greatest(p_espera_segundos, 0)), 0, clock_timestamp())
  on conflict (telefone) do update set
    propriedade_id = excluded.propriedade_id,
    remote_jid = excluded.remote_jid,
    responder_em = excluded.responder_em,
    tentativas = 0,
    ultima_em = excluded.ultima_em;

  return jsonb_build_object('situacao', 'ok', 'mensagem_id', v_id, 'telefone', v_chave);
end;
$$;

-- Pega a conversa vencida mais antiga e trava: o responder_em vira o fim da trava. Se chegar
-- mensagem nova enquanto o worker responde, bot_receber_mensagem troca o responder_em e o
-- bot_concluir_conversa percebe. Devolve {} quando não há nada pra responder.
create or replace function bot_pegar_conversa(p_trava_segundos integer default 180) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_conversa bot_conversas;
begin
  update bot_conversas c set
    responder_em = clock_timestamp() + make_interval(secs => p_trava_segundos),
    tentativas = c.tentativas + 1
  where c.telefone = (
    select telefone from bot_conversas
    where responder_em <= clock_timestamp()
    order by responder_em
    for update skip locked
    limit 1
  )
  returning * into v_conversa;

  if v_conversa.telefone is null then
    return '{}'::jsonb;
  end if;

  return jsonb_build_object(
    'telefone', v_conversa.telefone,
    'propriedade_id', v_conversa.propriedade_id,
    'remote_jid', v_conversa.remote_jid,
    'trava', v_conversa.responder_em,
    'tentativas', v_conversa.tentativas);
end;
$$;

-- Encerra a conversa pega com bot_pegar_conversa. Com p_adiar_segundos, devolve pra fila (erro
-- passageiro da IA: tenta de novo daqui a pouco). Devolve false quando chegou mensagem nova durante
-- a resposta — a conversa continua na fila com o horário que a mensagem nova marcou.
create or replace function bot_concluir_conversa(
  p_telefone text,
  p_trava timestamptz,
  p_adiar_segundos integer default null
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  update bot_conversas set
    responder_em = case when p_adiar_segundos is null then null
                        else clock_timestamp() + make_interval(secs => p_adiar_segundos) end,
    tentativas = case when p_adiar_segundos is null then 0 else tentativas end
  where telefone = p_telefone and responder_em = p_trava;
  return found;
end;
$$;

-- ============================================================
-- 3. Lista de vacas por situação (pergunta "vacas pra secar?", "quais estão prenhes?")
-- ============================================================

-- O bot de hoje devolvia o relatório inteiro ou só a contagem. Aqui volta a lista com os dados de
-- cada vaca e o agente escreve a resposta. Mesmas regras dos relatórios: reprodução pela cobertura
-- atual (coberturas_atuais), parto previsto = cobertura + 283, secar 60 dias antes, janela de
-- secagem de 5 dias atrás a 30 à frente (regra 7).
create or replace function bot_listar_vacas(p_telefone text, p_filtro text) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_propriedade_id uuid := _propriedade_do_telefone(p_telefone);
  v_hoje date := _hoje_fazenda();
  v_filtro text := coalesce(nullif(p_filtro, ''), 'todas');
  v_vacas jsonb;
begin
  if v_propriedade_id is null then
    return jsonb_build_object('ok', false, 'mensagem',
      'Seu número não está liberado no sistema. Fale com o técnico responsável.');
  end if;
  if v_filtro not in ('todas', 'em_lactacao', 'secas', 'novilhas', 'prenhes', 'vazias',
                      'aguardando_diagnostico', 'para_secar', 'partos_previstos') then
    return jsonb_build_object('ok', false, 'mensagem', format('Filtro desconhecido: %s', v_filtro));
  end if;

  with base as (
    select
      v.numero_identificacao as numero,
      v.nome,
      v.status_produtivo,
      p.data_parto as parto_atual,
      c.data_cobertura,
      c.diagnostico_prenhez,
      coalesce(t.nome, cb.touro_semen) as touro,
      case when c.diagnostico_prenhez = 'positivo' then c.data_cobertura + 283 end as parto_previsto
    from vacas v
    -- um parto só, mesmo com lactação duplicada de dado antigo
    left join lateral (
      select data_parto from partos where vaca_id = v.id and ativa order by data_parto desc limit 1
    ) p on true
    left join coberturas_atuais c on c.vaca_id = v.id
    left join coberturas cb on cb.id = c.id
    left join touros t on t.id = cb.touro_id
    where v.propriedade_id = v_propriedade_id
  ), filtradas as (
    select * from base
    where case v_filtro
      when 'todas' then true
      when 'em_lactacao' then status_produtivo = 'lactacao'
      when 'secas' then status_produtivo = 'seca'
      when 'novilhas' then status_produtivo = 'novilha'
      when 'prenhes' then diagnostico_prenhez = 'positivo'
      when 'vazias' then diagnostico_prenhez is distinct from 'positivo'
                         and diagnostico_prenhez is distinct from 'pendente'
      when 'aguardando_diagnostico' then diagnostico_prenhez = 'pendente'
      when 'para_secar' then status_produtivo = 'lactacao'
                             and parto_previsto - 60 between v_hoje - 5 and v_hoje + 30
      when 'partos_previstos' then parto_previsto is not null
    end
  )
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
    'numero', numero,
    'nome', nome,
    'situacao', status_produtivo,
    'parto_atual', parto_atual,
    'dias_lactacao', case when status_produtivo = 'lactacao' and parto_atual is not null then v_hoje - parto_atual end,
    'ultima_cobertura', data_cobertura,
    'dias_desde_cobertura', v_hoje - data_cobertura,
    'diagnostico', diagnostico_prenhez,
    'touro', touro,
    'parto_previsto', parto_previsto,
    'secar_em', parto_previsto - 60
  )) order by
    case when v_filtro in ('para_secar', 'partos_previstos') then parto_previsto end,
    case when v_filtro = 'aguardando_diagnostico' then data_cobertura end,
    numero), '[]'::jsonb)
  into v_vacas
  from filtradas;

  return jsonb_build_object('ok', true, 'filtro', v_filtro, 'hoje', v_hoje,
    'quantidade', jsonb_array_length(v_vacas), 'vacas', v_vacas);
end;
$$;

-- ============================================================
-- 4. Nome parecido ("Meias brancas" → Meias Branca)
-- ============================================================

-- Distância de edição (Levenshtein) escrita aqui pra não depender da extensão fuzzystrmatch, que o
-- PGlite dos testes não carrega. Os nomes são curtos e o rebanho é pequeno.
create or replace function _distancia_edicao(p_a text, p_b text) returns integer
language plpgsql
immutable
as $$
declare
  v_a text := coalesce(p_a, '');
  v_b text := coalesce(p_b, '');
  v_anterior integer[];
  v_atual integer[];
  i integer;
  j integer;
begin
  if v_a = v_b then return 0; end if;
  if length(v_a) = 0 then return length(v_b); end if;
  if length(v_b) = 0 then return length(v_a); end if;

  v_anterior := array(select generate_series(0, length(v_b)));
  for i in 1 .. length(v_a) loop
    v_atual := array[i];
    for j in 1 .. length(v_b) loop
      v_atual := v_atual || least(
        v_anterior[j + 1] + 1,
        v_atual[j] + 1,
        v_anterior[j] + case when substr(v_a, i, 1) = substr(v_b, j, 1) then 0 else 1 end);
    end loop;
    v_anterior := v_atual;
  end loop;
  return v_anterior[length(v_b) + 1];
end;
$$;

-- Acha a vaca pelo que o produtor falou: número, nome exato (mesma comparação de _nome_chave) ou,
-- sem nada exato, até 3 nomes parecidos pra o agente perguntar "você quis dizer...?". Nunca escolhe
-- sozinha: quem grava continua recebendo número ou nome exato.
create or replace function bot_buscar_vaca(p_telefone text, p_texto text) returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_propriedade_id uuid := _propriedade_do_telefone(p_telefone);
  v_chave text := _nome_chave(p_texto);
  v_exatas jsonb;
  v_parecidas jsonb;
begin
  if v_propriedade_id is null then
    return jsonb_build_object('ok', false, 'mensagem',
      'Seu número não está liberado no sistema. Fale com o técnico responsável.');
  end if;
  if v_chave is null then
    return jsonb_build_object('ok', false, 'mensagem', 'Diga o número ou o nome da vaca.');
  end if;

  -- "vaca 12", "12", "brinco 12"
  if v_chave ~ '^(vaca |brinco |n(umero|º|o)? ?)?\d{1,9}$' then
    select coalesce(jsonb_agg(jsonb_build_object('numero', numero_identificacao, 'nome', nome)), '[]'::jsonb)
    into v_exatas
    from vacas
    where propriedade_id = v_propriedade_id
      and numero_identificacao = (regexp_replace(v_chave, '\D', '', 'g'))::bigint;
    return jsonb_build_object('ok', true, 'exatas', v_exatas, 'parecidas', '[]'::jsonb);
  end if;

  v_chave := regexp_replace(v_chave, '^(a |o |vaca )', '');

  select coalesce(jsonb_agg(jsonb_build_object('numero', numero_identificacao, 'nome', nome)
           order by numero_identificacao), '[]'::jsonb)
  into v_exatas
  from vacas
  where propriedade_id = v_propriedade_id and _nome_chave(nome) = v_chave;

  if jsonb_array_length(v_exatas) > 0 then
    return jsonb_build_object('ok', true, 'exatas', v_exatas, 'parecidas', '[]'::jsonb);
  end if;

  -- parecido: um nome dentro do outro ("bizeu de andorinha" → Andorinha) ou poucas letras de
  -- diferença, proporcional ao tamanho (Juliette → Juliete, Marquezine → Marquise)
  with candidatas as (
    select numero_identificacao as numero, nome, _nome_chave(nome) as chave
    from vacas
    where propriedade_id = v_propriedade_id and _nome_chave(nome) is not null
  ), pontuadas as (
    select numero, nome,
      case
        when length(chave) >= 4 and length(v_chave) >= 4
             and (position(chave in v_chave) > 0 or position(v_chave in chave) > 0) then 0
        else _distancia_edicao(chave, v_chave)
      end as distancia,
      greatest(length(chave), length(v_chave)) as tamanho
    from candidatas
  )
  select coalesce(jsonb_agg(jsonb_build_object('numero', numero, 'nome', nome) order by distancia, numero), '[]'::jsonb)
  into v_parecidas
  from (
    select * from pontuadas
    where distancia <= greatest(2, round(tamanho * 0.4))
    order by distancia, numero
    limit 3
  ) x;

  return jsonb_build_object('ok', true, 'exatas', '[]'::jsonb, 'parecidas', v_parecidas);
end;
$$;

-- ============================================================
-- 5. Exclusão em duas etapas, com a pendência no banco
-- ============================================================

-- 1ª etapa: localiza (as mesmas bot_localizar_*_exclusao de antes) e guarda a pendência por 5
-- minutos. Quem apaga é bot_confirmar_exclusao, chamada pelo código do site quando o produtor
-- responde SIM — a IA nunca apaga (regra 6).
-- p_dados: leite → numero_vaca (ou nome_vaca), data, periodo; financeiro → tipo, categoria, data.
create or replace function bot_preparar_exclusao(p_telefone text, p_tipo text, p_dados jsonb) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_dados jsonb := coalesce(p_dados, '{}'::jsonb);
  v_resolvido jsonb;
  v_alvo jsonb;
  v_registro uuid;
begin
  if _propriedade_do_telefone(p_telefone) is null then
    return jsonb_build_object('ok', false, 'mensagem',
      'Seu número não está liberado no sistema. Fale com o técnico responsável.');
  end if;

  if p_tipo = 'leite' then
    v_resolvido := bot_resolver_vacas(p_telefone, v_dados);
    if not (v_resolvido->>'ok')::boolean then
      return v_resolvido;
    end if;
    v_dados := v_resolvido->'entidades';
    if nullif(v_dados->>'numero_vaca', '') is null then
      return jsonb_build_object('ok', false, 'mensagem', 'De qual vaca é o leite que você quer apagar?');
    end if;
    v_alvo := bot_localizar_leite_exclusao(p_telefone, (v_dados->>'numero_vaca')::integer,
      nullif(v_dados->>'data', '')::date, nullif(v_dados->>'periodo', ''));
    v_registro := nullif(v_alvo->>'registro_id', '')::uuid;
  elsif p_tipo = 'financeiro' then
    v_alvo := bot_localizar_financeiro_exclusao(p_telefone, nullif(v_dados->>'tipo', ''),
      nullif(v_dados->>'categoria', ''), nullif(v_dados->>'data', '')::date);
    v_registro := nullif(v_alvo->>'lancamento_id', '')::uuid;
  else
    return jsonb_build_object('ok', false, 'mensagem', format('Tipo de exclusão desconhecido: %s', p_tipo));
  end if;

  if not coalesce((v_alvo->>'ok')::boolean, false) or v_registro is null then
    return jsonb_build_object('ok', false, 'mensagem', v_alvo->>'mensagem');
  end if;

  insert into bot_exclusoes_pendentes (telefone, tipo, registro_id, expira_em)
  values (_telefone_chave(p_telefone), p_tipo, v_registro, clock_timestamp() + interval '5 minutes')
  on conflict (telefone) do update set
    tipo = excluded.tipo, registro_id = excluded.registro_id, expira_em = excluded.expira_em;

  return jsonb_build_object('ok', true, 'mensagem', v_alvo->>'mensagem');
end;
$$;

-- 2ª etapa: a resposta SIM/NÃO do produtor. Sem pendência válida devolve pendente=false e o site
-- manda a mensagem pro agente (o "sim" pode ser resposta a outra pergunta).
create or replace function bot_confirmar_exclusao(p_telefone text, p_confirma boolean) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_pendente bot_exclusoes_pendentes;
  v_resposta jsonb;
begin
  delete from bot_exclusoes_pendentes
  where telefone = _telefone_chave(p_telefone)
  returning * into v_pendente;

  if v_pendente.telefone is null or v_pendente.expira_em < clock_timestamp() then
    return jsonb_build_object('pendente', false);
  end if;

  if not p_confirma then
    return jsonb_build_object('pendente', true, 'ok', true,
      'mensagem', 'Exclusão cancelada. Nenhum registro foi apagado.');
  end if;

  v_resposta := case v_pendente.tipo
    when 'leite' then bot_excluir_leite(p_telefone, v_pendente.registro_id)
    else bot_excluir_financeiro(p_telefone, v_pendente.registro_id)
  end;
  return jsonb_build_object('pendente', true) || v_resposta;
end;
$$;

-- ============================================================
-- 6. Permissões: só a service role
-- ============================================================

revoke execute on function bot_receber_mensagem(text, text, text, text, integer) from public, anon, authenticated;
revoke execute on function bot_pegar_conversa(integer) from public, anon, authenticated;
revoke execute on function bot_concluir_conversa(text, timestamptz, integer) from public, anon, authenticated;
revoke execute on function bot_listar_vacas(text, text) from public, anon, authenticated;
revoke execute on function _distancia_edicao(text, text) from public, anon, authenticated;
revoke execute on function bot_buscar_vaca(text, text) from public, anon, authenticated;
revoke execute on function bot_preparar_exclusao(text, text, jsonb) from public, anon, authenticated;
revoke execute on function bot_confirmar_exclusao(text, boolean) from public, anon, authenticated;

grant execute on function bot_receber_mensagem(text, text, text, text, integer) to service_role;
grant execute on function bot_pegar_conversa(integer) to service_role;
grant execute on function bot_concluir_conversa(text, timestamptz, integer) to service_role;
grant execute on function bot_listar_vacas(text, text) to service_role;
grant execute on function bot_buscar_vaca(text, text) to service_role;
grant execute on function bot_preparar_exclusao(text, text, jsonb) to service_role;
grant execute on function bot_confirmar_exclusao(text, boolean) to service_role;
