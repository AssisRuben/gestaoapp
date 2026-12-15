-- Conversas do gestor (0076), lista mais completa (15/12/2026): só apareciam as fazendas que já
-- falaram com o agente do site (3 de 15 com WhatsApp). Agora vêm também os números ativos que ainda
-- não conversaram (tem_conversa = false), com o último uso do WhatsApp em interacoes_log (inclui a
-- época do n8n), o município, quem escreveu a última resposta e as mensagens do produtor em 7 dias.
-- O retorno mudou: precisa apagar a função antes.

drop function if exists gestor_listar_conversas(integer);

create function gestor_listar_conversas(p_limite integer default 300)
returns table (
  telefone text,
  propriedade_id uuid,
  nome_propriedade text,
  municipio text,
  ensaio boolean,
  tem_conversa boolean,
  ultima_em timestamptz,
  ultima_direcao text,
  ultimo_texto text,
  ultimo_tipo text,
  ultimo_autor text,
  aguardando boolean,
  humano_ate timestamptz,
  humano_nome text,
  mensagens_7d integer,
  ultimo_uso timestamptz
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
  with uso as (
    select l.propriedade_id, max(l.created_at) as ultimo
    from interacoes_log l
    where l.propriedade_id is not null
    group by l.propriedade_id
  ),
  conversas as (
    select c.telefone, c.propriedade_id, p.nome_propriedade, p.municipio,
           c.remote_jid like 'simulador:%' as ensaio,
           true as tem_conversa,
           coalesce(m.created_at, c.ultima_em) as ultima_em,
           m.direcao, m.texto, m.tipo,
           case when m.autor_id is not null
                then coalesce(_nome_usuario(ua.raw_user_meta_data), ua.email::text, 'Gestor') end as ultimo_autor,
           coalesce(m.direcao = 'entrada', false) as aguardando,
           case when c.humano_ate > clock_timestamp() then c.humano_ate end as humano_ate,
           case when c.humano_ate > clock_timestamp()
                then coalesce(_nome_usuario(u.raw_user_meta_data), u.email::text) end as humano_nome,
           (select count(*)::integer from bot_mensagens b
             where b.telefone = c.telefone and b.direcao = 'entrada'
               and b.created_at > clock_timestamp() - interval '7 days') as mensagens_7d,
           uso.ultimo as ultimo_uso
    from bot_conversas c
    left join propriedades p on p.id = c.propriedade_id
    left join auth.users u on u.id = c.humano_por
    left join uso on uso.propriedade_id = c.propriedade_id
    left join lateral (
      -- saída sem texto = silêncio do limite diário: não conta como resposta pra mostrar
      select b.created_at, b.direcao, b.texto, b.tipo, b.autor_id from bot_mensagens b
      where b.telefone = c.telefone and (b.direcao = 'entrada' or b.texto is not null)
      order by b.id desc limit 1
    ) m on true
    left join auth.users ua on ua.id = m.autor_id
  ),
  sem_conversa as (
    -- um por número (a chave sem o nono dígito), só números ativos
    select distinct on (_telefone_chave(w.telefone))
           _telefone_chave(w.telefone) as telefone, w.propriedade_id, p.nome_propriedade, p.municipio,
           false, false, null::timestamptz, null::text, null::text, null::text, null::text,
           false, null::timestamptz, null::text, 0, uso.ultimo
    from usuarios_whatsapp w
    join propriedades p on p.id = w.propriedade_id
    left join uso on uso.propriedade_id = w.propriedade_id
    where w.ativo
      and not exists (select 1 from bot_conversas c where c.telefone = _telefone_chave(w.telefone))
    order by _telefone_chave(w.telefone), w.created_at
  )
  select * from (
    select * from conversas
    union all
    select * from sem_conversa
  ) t
  -- quem conversa primeiro (mais recente no topo); depois os outros pelo último uso e pelo nome
  order by t.tem_conversa desc, t.ultima_em desc nulls last, t.ultimo_uso desc nulls last, t.nome_propriedade
  limit least(greatest(coalesce(p_limite, 300), 1), 500);
end;
$$;

revoke execute on function gestor_listar_conversas(integer) from public, anon;
grant execute on function gestor_listar_conversas(integer) to authenticated;
