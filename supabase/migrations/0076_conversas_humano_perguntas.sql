-- Aba Agente do gestor (15/12/2026): no lugar do simulador do WhatsApp,
--   1. Conversas: o gestor lê as conversas do agente e pode ASSUMIR uma — o agente fica calado nela
--      enquanto a pausa vale (2 h desde a última mensagem do gestor; devolver antes zera) e as
--      respostas do gestor saem pelo WhatsApp e ficam na conversa com o autor.
--   2. Perguntas: o gestor pergunta em português e a IA do site consulta o banco SÓ EM LEITURA
--      (gestor_consultar_banco) antes de responder.

-- ============================================================
-- 1. Intervenção humana
-- ============================================================

alter table bot_conversas add column if not exists humano_ate timestamptz;   -- agente calado até aqui
alter table bot_conversas add column if not exists humano_por uuid references auth.users(id) on delete set null;
alter table bot_mensagens add column if not exists autor_id uuid references auth.users(id) on delete set null; -- saída escrita por gente

-- Igual à 0075, mas pula conversa assumida pelo gestor. A mensagem que chega durante a pausa fica
-- na fila (responder_em marcado): se a pausa acabar com ela sem resposta, o agente responde.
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
      and (humano_ate is null or humano_ate <= clock_timestamp())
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

revoke execute on function bot_pegar_conversa(integer) from public, anon, authenticated;
grant execute on function bot_pegar_conversa(integer) to service_role;

-- Conversas mais recentes, com a última mensagem. "aguardando" = a última mensagem é do produtor
-- (ninguém respondeu ainda).
create or replace function gestor_listar_conversas(p_limite integer default 100)
returns table (
  telefone text,
  propriedade_id uuid,
  nome_propriedade text,
  ensaio boolean,
  ultima_em timestamptz,
  ultima_direcao text,
  ultimo_texto text,
  ultimo_tipo text,
  aguardando boolean,
  humano_ate timestamptz,
  humano_nome text
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode ver as conversas';
  end if;

  return query
  select c.telefone, c.propriedade_id, p.nome_propriedade,
         c.remote_jid like 'simulador:%',
         coalesce(m.created_at, c.ultima_em), m.direcao, m.texto, m.tipo,
         coalesce(m.direcao = 'entrada', false),
         case when c.humano_ate > clock_timestamp() then c.humano_ate end,
         case when c.humano_ate > clock_timestamp()
              then coalesce(_nome_usuario(u.raw_user_meta_data), u.email::text) end
  from bot_conversas c
  left join propriedades p on p.id = c.propriedade_id
  left join auth.users u on u.id = c.humano_por
  left join lateral (
    -- saída sem texto = silêncio do limite diário: não conta como resposta pra mostrar
    select b.created_at, b.direcao, b.texto, b.tipo from bot_mensagens b
    where b.telefone = c.telefone and (b.direcao = 'entrada' or b.texto is not null)
    order by b.id desc limit 1
  ) m on true
  order by coalesce(m.created_at, c.ultima_em) desc
  limit least(greatest(coalesce(p_limite, 100), 1), 300);
end;
$$;

revoke execute on function gestor_listar_conversas(integer) from public, anon;
grant execute on function gestor_listar_conversas(integer) to authenticated;

-- Mensagens de uma conversa (as mais recentes, em ordem), com quem escreveu cada resposta.
create or replace function gestor_ler_conversa(p_telefone text, p_limite integer default 80)
returns table (
  id bigint,
  direcao text,
  tipo text,
  texto text,
  autor_nome text,
  created_at timestamptz
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode ver as conversas';
  end if;

  return query
  select * from (
    select b.id, b.direcao, b.tipo, b.texto,
           case when b.autor_id is not null
                then coalesce(_nome_usuario(u.raw_user_meta_data), u.email::text, 'Gestor') end,
           b.created_at
    from bot_mensagens b
    left join auth.users u on u.id = b.autor_id
    where b.telefone = p_telefone and (b.direcao = 'entrada' or b.texto is not null)
    order by b.id desc
    limit least(greatest(coalesce(p_limite, 80), 1), 300)
  ) x
  order by x.id;
end;
$$;

revoke execute on function gestor_ler_conversa(text, integer) from public, anon;
grant execute on function gestor_ler_conversa(text, integer) to authenticated;

-- Assume (p_assumir = true: agente calado por 2 h) ou devolve ao agente (false). Devolve pra onde a
-- resposta vai — o site envia pelo WhatsApp e depois chama gestor_gravar_resposta.
create or replace function gestor_assumir_conversa(p_telefone text, p_assumir boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_conversa bot_conversas;
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode assumir conversas';
  end if;

  update bot_conversas set
    humano_ate = case when p_assumir then clock_timestamp() + interval '2 hours' end,
    humano_por = case when p_assumir then auth.uid() end
  where telefone = p_telefone
  returning * into v_conversa;

  if v_conversa.telefone is null then
    return jsonb_build_object('ok', false, 'mensagem', 'Conversa não encontrada.');
  end if;

  return jsonb_build_object(
    'ok', true,
    'remote_jid', v_conversa.remote_jid,
    'ensaio', v_conversa.remote_jid like 'simulador:%',
    'humano_ate', v_conversa.humano_ate);
end;
$$;

revoke execute on function gestor_assumir_conversa(text, boolean) from public, anon;
grant execute on function gestor_assumir_conversa(text, boolean) to authenticated;

-- Grava a resposta do gestor (já enviada pelo WhatsApp) e renova a pausa de 2 h. Fecha o lote: o
-- agente não volta a responder as mensagens que o gestor já respondeu.
create or replace function gestor_gravar_resposta(p_telefone text, p_texto text, p_evolution_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_conversa bot_conversas;
  v_texto text := nullif(trim(coalesce(p_texto, '')), '');
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode responder conversas';
  end if;
  if v_texto is null then
    return jsonb_build_object('ok', false, 'mensagem', 'Escreva a mensagem.');
  end if;

  update bot_conversas set
    humano_ate = clock_timestamp() + interval '2 hours',
    humano_por = auth.uid()
  where telefone = p_telefone
  returning * into v_conversa;

  if v_conversa.telefone is null then
    return jsonb_build_object('ok', false, 'mensagem', 'Conversa não encontrada.');
  end if;

  insert into bot_mensagens (telefone, propriedade_id, direcao, tipo, texto, evolution_id, autor_id)
  values (v_conversa.telefone, v_conversa.propriedade_id, 'saida', 'texto', v_texto,
          nullif(p_evolution_id, ''), auth.uid());

  return jsonb_build_object('ok', true, 'humano_ate', v_conversa.humano_ate);
end;
$$;

revoke execute on function gestor_gravar_resposta(text, text, text) from public, anon;
grant execute on function gestor_gravar_resposta(text, text, text) to authenticated;

-- ============================================================
-- 2. Perguntas ao banco (só leitura)
-- ============================================================

-- Tabelas e views do schema public com as colunas: é o mapa que a IA recebe pra escrever o SQL.
create or replace function gestor_esquema_banco() returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v text;
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode consultar o banco';
  end if;

  select string_agg(
           format('%s %s(%s)', case when c.relkind in ('v', 'm') then 'view' else 'tabela' end, c.relname, x.cols),
           E'\n' order by c.relname)
  into v
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  cross join lateral (
    select string_agg(a.attname || ' ' || format_type(a.atttypid, a.atttypmod), ', ' order by a.attnum) as cols
    from pg_attribute a
    where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
  ) x
  where n.nspname = 'public' and c.relkind in ('r', 'v', 'm', 'p');
  return coalesce(v, '');
end;
$$;

revoke execute on function gestor_esquema_banco() from public, anon;
grant execute on function gestor_esquema_banco() to authenticated;

-- Roda UM select escrito pela IA e devolve as linhas em JSON (no máximo p_limite).
--   * nunca grava: a transação vira somente leitura antes da consulta (Postgres recusa INSERT,
--     UPDATE, DELETE, nextval... até dentro de outras funções, e não deixa voltar pra escrita);
--   * só o schema public: schemas do Supabase (auth, storage, vault...) e funções que leem por
--     nome/texto (query_to_xml, regclass, ts_stat...) são recusados;
--   * só gestor; chamada com a sessão dele (o tempo limite do papel authenticated vale).
create or replace function gestor_consultar_banco(p_sql text, p_limite integer default 200)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_sql text := btrim(coalesce(p_sql, ''));
  v_linhas jsonb;
begin
  if not _eh_gestor() then
    raise exception 'apenas o gestor do programa pode consultar o banco';
  end if;

  set local transaction_read_only = on;

  v_sql := btrim(regexp_replace(v_sql, ';\s*$', ''));
  if v_sql = '' then
    raise exception 'consulta vazia';
  end if;
  if position(';' in v_sql) > 0 then
    raise exception 'uma consulta só, sem ponto e vírgula no meio';
  end if;
  if v_sql !~* '^(select|with)\M' then
    raise exception 'só consultas SELECT (ou WITH ... SELECT)';
  end if;
  if v_sql ~ '/\*' or v_sql ~* 'u&' then
    raise exception 'sem comentários /* */ nem nomes com U&';
  end if;
  if v_sql ~* '"?\m(auth|storage|vault|realtime|net|cron|pgsodium|pgsodium_masks|extensions|graphql|graphql_public|supabase_functions|supabase_migrations|pgbouncer|pg_catalog|pg_toast|information_schema)"?\s*\.' then
    raise exception 'só as tabelas do schema public';
  end if;
  if v_sql ~* '(_to_xml|xmlschema|ts_stat|regclass|regproc|regnamespace|\mto_reg|pg_read|pg_ls_|\mlo_|dblink|set_config|current_setting|pg_stat|pg_authid|pg_shadow|pg_user|pg_roles|pg_settings|pg_sleep|pg_terminate|pg_cancel|gestor_consultar_banco)' then
    raise exception 'função ou objeto não permitido nesta consulta';
  end if;

  -- quebra de linha antes do parêntese: um comentário "--" no fim da consulta não engole o resto
  execute format(
    E'select coalesce(jsonb_agg(to_jsonb(q)), ''[]''::jsonb) from (select * from (\n%s\n) s limit %s) q',
    v_sql, least(greatest(coalesce(p_limite, 200), 1), 500))
  into v_linhas;
  return v_linhas;
end;
$$;

revoke execute on function gestor_consultar_banco(text, integer) from public, anon;
grant execute on function gestor_consultar_banco(text, integer) to authenticated;
