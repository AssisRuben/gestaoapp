-- Testes de regressão para as funções RPC de negócio: cadastrar_vaca, registrar_parto
-- (incluindo o arquivamento de lactação encerrada), secar_vaca, confirmar_diagnostico, o
-- saldo e baixa de doses do programa de sêmen, indicadores reprodutivos do programa, as
-- funções do bot do WhatsApp e o cálculo de indicadores da linha de base.
--
-- Como rodar: cole este arquivo inteiro no SQL Editor do Supabase e execute. Roda inteiro
-- dentro de uma transação e sempre termina com ROLLBACK — não deixa nenhum dado de teste
-- no banco (nem em caso de falha, já que um erro não tratado também desfaz a transação).
-- Pode rodar quantas vezes quiser, a qualquer momento.
--
-- Se tudo passar: "NOTICE: TODOS OS TESTES PASSARAM" no final.
-- Se algo falhar: o editor mostra o erro com "FALHOU [nome_da_funcao]: ..." dizendo o que
-- quebrou.
--
-- Usa um usuário já existente em auth.users pra representar "quem está logado" (nenhuma
-- função aqui roda sem um auth.uid() vinculado à propriedade) — precisa existir pelo menos
-- uma conta cadastrada no projeto pra rodar este arquivo.

begin;

do $$
declare
  v_usuario_id uuid;
  v_propriedade_id uuid;
  v_vaca_mae_id uuid;
  v_vaca_filha_id uuid;
  v_bezerro_1 uuid;
  v_bezerro_2 uuid;
  v_cobertura_a uuid;
  v_cobertura_b uuid;
  v_cobertura_c uuid;
  v_parto_1 partos;
  v_parto_2 partos;
  v_status text;
  v_touro_id uuid;
  v_entrega_id uuid;
  v_vaca_prog_id uuid;
  v_cob_prog_1 uuid;
  v_cob_prog_2 uuid;
  v_cob_prog_3 uuid;
  v_saldo integer;
  v_prop_ind uuid;
  v_vaca_a uuid;
  v_vaca_b uuid;
  v_vaca_c uuid;
  v_parto_a uuid;
  v_parto_b uuid;
  v_ind record;
  v_baixa_id uuid;
  v_bezerro_parto2 bezerros;
  v_bot jsonb;
  v_tecnico_id uuid;
  v_prop_sem uuid;
  v_qtd integer;
  v_vaca_status uuid;
  v_cob_status uuid;
  v_vaca_bot uuid;
  v_alvo_bot jsonb;
  v_num_auto integer;
begin
  select id into v_usuario_id from auth.users limit 1;
  if v_usuario_id is null then
    raise exception 'nenhum usuário em auth.users — crie ao menos uma conta antes de rodar os testes';
  end if;

  insert into propriedades (nome_propriedade, nome_produtor)
  values ('__teste_rpc__', '__teste_rpc__')
  returning id into v_propriedade_id;

  insert into usuarios_propriedades (usuario_id, propriedade_id)
  values (v_usuario_id, v_propriedade_id);

  -- impersona esse usuário nesta transação — é assim que auth.uid() (usado em todas as
  -- checagens de autorização das funções) sabe "quem está logado" fora de uma requisição real
  perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

  -- ============================================================
  -- cadastrar_vaca
  -- ============================================================

  perform cadastrar_vaca(v_propriedade_id);
  if not exists (select 1 from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 1) then
    raise exception 'FALHOU [cadastrar_vaca]: sem número explícito deveria começar em 1';
  end if;
  select id into v_vaca_mae_id from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 1;

  perform cadastrar_vaca(v_propriedade_id);
  if not exists (select 1 from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 2) then
    raise exception 'FALHOU [cadastrar_vaca]: numeração deveria ser sequencial (MAX+1)';
  end if;

  begin
    perform cadastrar_vaca(v_propriedade_id, 1);
    raise exception 'FALHOU [cadastrar_vaca]: deveria rejeitar número 1 duplicado';
  exception when others then
    if sqlerrm not ilike '%já existe uma vaca%' then
      raise exception 'FALHOU [cadastrar_vaca]: erro inesperado no teste de duplicata: %', sqlerrm;
    end if;
  end;

  -- bezerro "antigo" (sem número, cadastrado antes da regra 4 existir) — deve linkar pelo
  -- fallback (mais recente sem vaca_id_gerada)
  insert into bezerros (propriedade_id, mae_id, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_mae_id, 'femea', current_date - 400)
  returning id into v_bezerro_1;

  perform cadastrar_vaca(v_propriedade_id, null, v_vaca_mae_id);
  if not exists (select 1 from bezerros where id = v_bezerro_1 and vaca_id_gerada is not null) then
    raise exception 'FALHOU [cadastrar_vaca]: deveria linkar o bezerro sem número pelo fallback (created_at)';
  end if;

  -- bezerro "novo" (com número, gerado por um parto) — deve linkar pelo número, etapa 1
  insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_mae_id, 50, 'femea', current_date - 10)
  returning id into v_bezerro_2;

  perform cadastrar_vaca(v_propriedade_id, 50, v_vaca_mae_id);
  if not exists (select 1 from bezerros where id = v_bezerro_2 and vaca_id_gerada is not null) then
    raise exception 'FALHOU [cadastrar_vaca]: deveria linkar o bezerro pelo número quando o número bate (etapa 1)';
  end if;

  -- ============================================================
  -- registrar_parto + arquivamento de lactação encerrada
  -- ============================================================

  select id into v_vaca_filha_id from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 50;

  -- cobertura que resultou no primeiro parto — fica fora de qualquer janela de arquivamento
  -- (a janela só cobre o período ENTRE dois partos), deve continuar viva pra sempre
  -- 280 dias antes do parto: gestação plausível (0052 só liga cobertura com 240 a 310 dias)
  perform registrar_cobertura(v_vaca_filha_id, current_date - 580, 'touro-teste-1');
  select id into v_cobertura_a from coberturas where vaca_id = v_vaca_filha_id order by data_cobertura desc limit 1;
  perform confirmar_diagnostico(v_cobertura_a, 'positivo');

  -- 300 dias antes do segundo parto: menos de 240 é recusado como parto duplicado (0039)
  v_parto_1 := registrar_parto(v_vaca_filha_id, current_date - 300, 101, 'femea');
  if v_parto_1.iep is not null then
    raise exception 'FALHOU [registrar_parto]: primeiro parto da vaca deveria ter iep null';
  end if;
  if v_parto_1.cobertura_id is distinct from v_cobertura_a then
    raise exception 'FALHOU [registrar_parto]: cobertura_id do primeiro parto deveria ser a confirmada positiva';
  end if;

  select status_produtivo into v_status from vacas where id = v_vaca_filha_id;
  if v_status <> 'lactacao' then
    raise exception 'FALHOU [registrar_parto]: status_produtivo deveria virar lactacao';
  end if;

  -- leite lançado durante a lactação que está prestes a fechar
  insert into controle_leite (vaca_id, parto_id, litros, data_controle)
  values (v_vaca_filha_id, v_parto_1.id, 18, current_date - 100);

  -- tentativa de cobertura que falhou durante a lactação — deve ser arquivada junto quando a
  -- lactação fechar
  perform registrar_cobertura(v_vaca_filha_id, current_date - 290, 'touro-teste-2');
  select id into v_cobertura_c from coberturas where vaca_id = v_vaca_filha_id and data_cobertura = current_date - 290;
  perform confirmar_diagnostico(v_cobertura_c, 'negativo');

  -- cobertura que emplacou — vira cobertura_id do próximo parto, deve continuar viva
  perform registrar_cobertura(v_vaca_filha_id, current_date - 280, 'touro-teste-3');
  select id into v_cobertura_b from coberturas where vaca_id = v_vaca_filha_id and data_cobertura = current_date - 280;
  perform confirmar_diagnostico(v_cobertura_b, 'positivo');

  v_parto_2 := registrar_parto(v_vaca_filha_id, current_date, 102, 'macho');

  if v_parto_2.iep is distinct from 300 then
    raise exception 'FALHOU [registrar_parto]: iep do segundo parto calculado errado (esperado 300, veio %)', v_parto_2.iep;
  end if;
  if v_parto_2.cobertura_id is distinct from v_cobertura_b then
    raise exception 'FALHOU [registrar_parto]: cobertura_id do parto novo deveria ser a confirmada mais recente';
  end if;

  if exists (select 1 from partos where id = v_parto_1.id) then
    raise exception 'FALHOU [arquivamento]: o parto fechado deveria ter saído de partos';
  end if;
  if not exists (select 1 from partos_historico where id = v_parto_1.id) then
    raise exception 'FALHOU [arquivamento]: o parto fechado deveria estar em partos_historico';
  end if;

  if exists (select 1 from controle_leite where parto_id = v_parto_1.id) then
    raise exception 'FALHOU [arquivamento]: leite da lactação fechada deveria ter saído de controle_leite';
  end if;
  if not exists (select 1 from controle_leite_historico where parto_id = v_parto_1.id) then
    raise exception 'FALHOU [arquivamento]: leite da lactação fechada deveria estar em controle_leite_historico';
  end if;

  if exists (select 1 from coberturas where id = v_cobertura_c) then
    raise exception 'FALHOU [arquivamento]: cobertura negativa dentro da lactação fechada deveria ter saído de coberturas';
  end if;
  if not exists (select 1 from coberturas_historico where id = v_cobertura_c) then
    raise exception 'FALHOU [arquivamento]: cobertura negativa dentro da lactação fechada deveria estar em coberturas_historico';
  end if;

  if not exists (select 1 from coberturas where id = v_cobertura_b) then
    raise exception 'FALHOU [arquivamento]: a cobertura vinculada ao parto novo não deveria ser arquivada';
  end if;
  if not exists (select 1 from coberturas where id = v_cobertura_a) then
    raise exception 'FALHOU [arquivamento]: a cobertura anterior ao primeiro parto não deveria ser arquivada (fica fora de qualquer janela)';
  end if;

  if not exists (select 1 from bezerros where parto_id is null and mae_id = v_vaca_filha_id and numero_identificacao = 101) then
    raise exception 'FALHOU [arquivamento]: bezerro do parto arquivado deveria ter parto_id nulo, mas continuar existindo';
  end if;

  -- ============================================================
  -- secar_vaca
  -- ============================================================

  begin
    perform secar_vaca(v_vaca_mae_id); -- essa vaca é 'novilha', não 'lactacao'
    raise exception 'FALHOU [secar_vaca]: deveria rejeitar vaca que não está em lactação';
  exception when others then
    if sqlerrm not ilike '%só é possível secar%' then
      raise exception 'FALHOU [secar_vaca]: erro inesperado: %', sqlerrm;
    end if;
  end;

  perform secar_vaca(v_vaca_filha_id); -- essa está em lactacao (do segundo parto)
  select status_produtivo into v_status from vacas where id = v_vaca_filha_id;
  if v_status <> 'seca' then
    raise exception 'FALHOU [secar_vaca]: deveria marcar a vaca como seca';
  end if;

  -- ============================================================
  -- confirmar_diagnostico (regra 3 do CLAUDE.md: só a cobertura certa, nunca todas da vaca)
  -- ============================================================

  perform registrar_cobertura(v_vaca_mae_id, current_date - 20, 'touro-teste-4');
  perform registrar_cobertura(v_vaca_mae_id, current_date - 5, 'touro-teste-5');

  perform confirmar_diagnostico(
    (select id from coberturas where vaca_id = v_vaca_mae_id and data_cobertura = current_date - 5),
    'negativo'
  );

  if (select diagnostico_prenhez from coberturas where vaca_id = v_vaca_mae_id and data_cobertura = current_date - 20) <> 'pendente' then
    raise exception 'FALHOU [confirmar_diagnostico]: não deveria alterar outras coberturas da mesma vaca';
  end if;

  if (select diagnostico_prenhez from coberturas where vaca_id = v_vaca_mae_id and data_cobertura = current_date - 5) <> 'negativo' then
    raise exception 'FALHOU [confirmar_diagnostico]: deveria ter atualizado a cobertura certa';
  end if;

  begin
    perform confirmar_diagnostico(
      (select id from coberturas where vaca_id = v_vaca_mae_id and data_cobertura = current_date - 20),
      'talvez'
    );
    raise exception 'FALHOU [confirmar_diagnostico]: deveria rejeitar diagnóstico inválido';
  exception when others then
    if sqlerrm not ilike '%diagnóstico inválido%' then
      raise exception 'FALHOU [confirmar_diagnostico]: erro inesperado no teste de valor inválido: %', sqlerrm;
    end if;
  end;

  -- ============================================================
  -- programa de sêmen: saldo de doses (0018_programa_semen.sql)
  -- ============================================================

  insert into touros (nome, codigo) values ('__touro_teste__', '__TESTE__') returning id into v_touro_id;
  insert into entregas_doses (propriedade_id, touro_id, quantidade, data_entrega)
  values (v_propriedade_id, v_touro_id, 3, current_date - 320)
  returning id into v_entrega_id;

  v_vaca_prog_id := (cadastrar_vaca(v_propriedade_id)).id;

  begin
    perform registrar_cobertura(v_vaca_prog_id, current_date - 300, null, v_touro_id, true);
    raise exception 'FALHOU [programa]: entrega não confirmada não deveria dar saldo';
  exception when others then
    if sqlerrm not ilike '%confirme o recebimento%' then
      raise exception 'FALHOU [programa]: erro inesperado sem confirmação: %', sqlerrm;
    end if;
  end;

  perform confirmar_recebimento_doses(v_entrega_id);

  begin
    perform confirmar_recebimento_doses(v_entrega_id);
    raise exception 'FALHOU [programa]: não deveria confirmar a mesma entrega duas vezes';
  exception when others then
    if sqlerrm not ilike '%já foi confirmada%' then
      raise exception 'FALHOU [programa]: erro inesperado na confirmação dupla: %', sqlerrm;
    end if;
  end;

  v_cob_prog_1 := (registrar_cobertura(v_vaca_prog_id, current_date - 580, null, v_touro_id, true)).id;
  if (select touro_semen from coberturas where id = v_cob_prog_1) is distinct from '__touro_teste__' then
    raise exception 'FALHOU [programa]: touro_semen deveria receber o nome do touro do catálogo';
  end if;
  perform confirmar_diagnostico(v_cob_prog_1, 'positivo');
  perform registrar_parto(v_vaca_prog_id, current_date - 300, null, 'femea');

  if not exists (
    select 1 from bezerros where mae_id = v_vaca_prog_id and touro_id = v_touro_id
  ) then
    raise exception 'FALHOU [programa]: bezerro deveria herdar o touro da cobertura do parto';
  end if;

  v_cob_prog_2 := (registrar_cobertura(v_vaca_prog_id, current_date - 150, null, v_touro_id, true)).id;
  perform confirmar_diagnostico(v_cob_prog_2, 'negativo');

  v_cob_prog_3 := (registrar_cobertura(v_vaca_prog_id, current_date - 100, null, v_touro_id, true)).id;

  select saldo into v_saldo from saldo_doses
  where propriedade_id = v_propriedade_id and touro_id = v_touro_id;
  if v_saldo is distinct from 0 then
    raise exception 'FALHOU [programa]: saldo deveria ser 0 depois de usar as 3 doses (veio %)', v_saldo;
  end if;

  begin
    perform registrar_cobertura(v_vaca_prog_id, current_date - 90, null, v_touro_id, true);
    raise exception 'FALHOU [programa]: não deveria usar dose sem saldo';
  exception when others then
    if sqlerrm not ilike '%sem saldo%' then
      raise exception 'FALHOU [programa]: erro inesperado sem saldo: %', sqlerrm;
    end if;
  end;

  -- excluir uma cobertura lançada por engano devolve a dose
  perform deletar_cobertura(v_cob_prog_3);
  select saldo into v_saldo from saldo_doses
  where propriedade_id = v_propriedade_id and touro_id = v_touro_id;
  if v_saldo is distinct from 1 then
    raise exception 'FALHOU [programa]: excluir a cobertura deveria devolver a dose (saldo esperado 1, veio %)', v_saldo;
  end if;

  -- o segundo parto arquiva a cobertura negativa; a dose dela continua contando como usada
  perform registrar_parto(v_vaca_prog_id, current_date, null, 'macho');
  if not exists (
    select 1 from coberturas_historico where id = v_cob_prog_2 and dose_programa and touro_id = v_touro_id
  ) then
    raise exception 'FALHOU [programa]: arquivamento deveria levar touro_id e dose_programa pro histórico';
  end if;

  select saldo into v_saldo from saldo_doses
  where propriedade_id = v_propriedade_id and touro_id = v_touro_id;
  if v_saldo is distinct from 1 then
    raise exception 'FALHOU [programa]: arquivar a cobertura não deveria devolver a dose ao saldo (esperado 1, veio %)', v_saldo;
  end if;

  -- o segundo parto não tem cobertura positiva nova (a de 300 dias atrás já gerou o primeiro):
  -- não pode herdar o touro/dose do parto anterior
  if (select cobertura_id from partos where vaca_id = v_vaca_prog_id and ativa) is not null then
    raise exception 'FALHOU [registrar_parto]: segundo parto não deveria reaproveitar cobertura que já gerou parto';
  end if;
  select * into v_bezerro_parto2 from bezerros
  where mae_id = v_vaca_prog_id and data_nascimento = current_date;
  if v_bezerro_parto2.dose_programa or v_bezerro_parto2.touro_id is not null then
    raise exception 'FALHOU [registrar_parto]: bezerro do segundo parto não deveria contar como do programa';
  end if;

  -- ============================================================
  -- indicadores_reprodutivos_programa (0021)
  -- ============================================================
  -- doses usadas: a de 300 dias (positiva, pariu) e a de 150 (negativa, arquivada)
  select * into v_ind from indicadores_reprodutivos_programa where propriedade_id = v_propriedade_id;
  if v_ind.doses_usadas <> 2 or v_ind.prenhezes <> 1 or v_ind.negativos <> 1 or v_ind.matrizes_inseminadas <> 1 then
    raise exception 'FALHOU [indicadores_programa]: contagem errada (doses %, prenhezes %, negativos %, matrizes %)',
      v_ind.doses_usadas, v_ind.prenhezes, v_ind.negativos, v_ind.matrizes_inseminadas;
  end if;
  if v_ind.taxa_concepcao <> 50.0 or v_ind.doses_por_prenhez <> 2.00 then
    raise exception 'FALHOU [indicadores_programa]: taxa % / doses por prenhez % (esperado 50 / 2)',
      v_ind.taxa_concepcao, v_ind.doses_por_prenhez;
  end if;
  if v_ind.gestacoes_em_curso <> 0 or v_ind.nascimentos <> 1 or v_ind.femeas <> 1 then
    raise exception 'FALHOU [indicadores_programa]: gestações % / nascimentos % / fêmeas % (esperado 0 / 1 / 1)',
      v_ind.gestacoes_em_curso, v_ind.nascimentos, v_ind.femeas;
  end if;

  -- ============================================================
  -- baixa de doses (0021) — saldo atual desse touro: 1
  -- ============================================================
  begin
    perform registrar_baixa_doses(v_propriedade_id, v_touro_id, 2, 'perda', current_date);
    raise exception 'FALHOU [baixa]: não deveria baixar mais doses do que o saldo';
  exception when others then
    if sqlerrm not ilike '%sem saldo%' then
      raise exception 'FALHOU [baixa]: erro inesperado: %', sqlerrm;
    end if;
  end;

  begin
    perform registrar_baixa_doses(v_propriedade_id, v_touro_id, 1, 'roubada', current_date);
    raise exception 'FALHOU [baixa]: deveria rejeitar motivo inválido';
  exception when others then
    if sqlerrm not ilike '%motivo inválido%' then
      raise exception 'FALHOU [baixa]: erro inesperado no motivo: %', sqlerrm;
    end if;
  end;

  v_baixa_id := (registrar_baixa_doses(v_propriedade_id, v_touro_id, 1, 'perda', current_date, 'botijão')).id;
  select saldo into v_saldo from saldo_doses where propriedade_id = v_propriedade_id and touro_id = v_touro_id;
  if v_saldo is distinct from 0 then
    raise exception 'FALHOU [baixa]: saldo deveria zerar depois da baixa (veio %)', v_saldo;
  end if;

  begin
    perform registrar_cobertura(v_vaca_prog_id, current_date, null, v_touro_id, true);
    raise exception 'FALHOU [baixa]: dose baixada não deveria poder ser usada';
  exception when others then
    if sqlerrm not ilike '%sem saldo%' then
      raise exception 'FALHOU [baixa]: erro inesperado ao usar dose baixada: %', sqlerrm;
    end if;
  end;

  perform deletar_baixa_doses(v_baixa_id);
  select saldo into v_saldo from saldo_doses where propriedade_id = v_propriedade_id and touro_id = v_touro_id;
  if v_saldo is distinct from 1 then
    raise exception 'FALHOU [baixa]: desfazer a baixa deveria devolver a dose (veio %)', v_saldo;
  end if;

  -- ============================================================
  -- funções do bot (0022) — saldo desse touro: 1; vaca número 1 = v_vaca_mae_id
  -- ============================================================
  insert into usuarios_whatsapp (propriedade_id, telefone) values (v_propriedade_id, '5500000000001');

  v_bot := bot_registrar_cobertura('5599999999999@s.whatsapp.net', 1, current_date, 'qualquer');
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot]: telefone não cadastrado deveria ser recusado';
  end if;

  v_bot := bot_registrar_cobertura('5500000000001@s.whatsapp.net', 9999, current_date, null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%não encontrei a vaca 9999%' then
    raise exception 'FALHOU [bot]: vaca inexistente deveria responder sem erro (veio %)', v_bot;
  end if;

  -- nome falado com acento/maiúscula/espaço diferente do catálogo ('__touro_teste__')
  v_bot := bot_registrar_cobertura('5500000000001@s.whatsapp.net', 1, current_date, 'Touro Testé');
  if not (v_bot->>'ok')::boolean or not (v_bot->>'dose_programa')::boolean then
    raise exception 'FALHOU [bot]: touro do programa com saldo deveria gastar dose (veio %)', v_bot;
  end if;
  if (v_bot->>'saldo_restante')::integer <> 0 then
    raise exception 'FALHOU [bot]: saldo restante deveria ser 0 (veio %)', v_bot->>'saldo_restante';
  end if;
  if not exists (
    select 1 from coberturas where vaca_id = v_vaca_mae_id and data_cobertura = current_date
      and touro_id = v_touro_id and dose_programa
  ) then
    raise exception 'FALHOU [bot]: cobertura do bot deveria ficar ligada ao touro e à dose';
  end if;

  -- sem saldo: liga o touro do catálogo, mas não gasta dose
  v_bot := bot_registrar_cobertura('5500000000001', 1, current_date - 1, '__TESTE__');
  if not (v_bot->>'ok')::boolean or (v_bot->>'dose_programa')::boolean then
    raise exception 'FALHOU [bot]: sem saldo, deveria registrar sem dose do programa (veio %)', v_bot;
  end if;

  -- parto pelo bot passa pela mesma regra do site (cria bezerro, status lactação)
  v_bot := bot_registrar_parto('5500000000001@s.whatsapp.net', 1, current_date, null, 'Femea');
  if not (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_registrar_parto]: deveria registrar (veio %)', v_bot;
  end if;
  if (select status_produtivo from vacas where id = v_vaca_mae_id) <> 'lactacao'
     or not exists (select 1 from bezerros where mae_id = v_vaca_mae_id and data_nascimento = current_date and sexo = 'femea') then
    raise exception 'FALHOU [bot_registrar_parto]: deveria criar a bezerra e pôr a vaca em lactação';
  end if;

  -- numa vaca sem parto (na vaca 1, um segundo parto no mesmo dia já cai na trava de duplicado, 0039)
  insert into vacas (propriedade_id, numero_identificacao, status_produtivo) values (v_propriedade_id, 90960, 'novilha');
  v_bot := bot_registrar_parto('5500000000001', 90960, current_date, 1, null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%já existe um animal%' then
    raise exception 'FALHOU [bot_registrar_parto]: número de bezerro repetido deveria virar mensagem (veio %)', v_bot;
  end if;

  -- ============================================================
  -- calcular_indicadores / sugerir_linha_base (0019_adesao_linha_base.sql)
  -- ============================================================

  -- fazenda separada, com dados montados à mão pra conferir cada número
  insert into propriedades (nome_propriedade, nome_produtor)
  values ('__teste_indicadores__', '__teste__') returning id into v_prop_ind;
  insert into usuarios_propriedades (usuario_id, propriedade_id) values (v_usuario_id, v_prop_ind);

  insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
  values (v_prop_ind, 1, 'lactacao') returning id into v_vaca_a;
  insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
  values (v_prop_ind, 2, 'lactacao') returning id into v_vaca_b;
  insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
  values (v_prop_ind, 3, 'seca') returning id into v_vaca_c;
  insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
  values (v_prop_ind, 4, 'novilha');

  insert into partos (vaca_id, data_parto) values (v_vaca_a, current_date - 60) returning id into v_parto_a;
  insert into partos (vaca_id, data_parto) values (v_vaca_b, current_date - 60) returning id into v_parto_b;

  -- vaca A: 10 + 8 no mesmo dia (= 18) e 20 noutro dia; vaca B: 14; pesagem de 40 dias atrás
  -- fica fora da janela de 30 dias. Média por vaca/dia = (18 + 20 + 14) / 3 = 17.33
  insert into controle_leite (vaca_id, parto_id, litros, data_controle) values
    (v_vaca_a, v_parto_a, 10, current_date - 1),
    (v_vaca_a, v_parto_a, 8, current_date - 1),
    (v_vaca_a, v_parto_a, 20, current_date - 5),
    (v_vaca_b, v_parto_b, 14, current_date - 2),
    (v_vaca_b, v_parto_b, 100, current_date - 40);

  insert into bezerros (propriedade_id, mae_id, sexo, numero_identificacao) values
    (v_prop_ind, v_vaca_a, 'femea', 10),
    (v_prop_ind, v_vaca_b, 'macho', 11),
    (v_prop_ind, v_vaca_c, 'natimorto', 12);

  -- dois meses com lançamento (5 e 70 dias atrás caem sempre em meses diferentes); o de 400
  -- dias atrás fica fora da janela de 12 meses
  insert into financeiro (propriedade_id, tipo, categoria, valor, data) values
    (v_prop_ind, 'receita', 'venda de leite', 6000, current_date - 5),
    (v_prop_ind, 'despesa', 'racao', 3000, current_date - 5),
    (v_prop_ind, 'despesa', 'racao', 1000, current_date - 70),
    (v_prop_ind, 'despesa', 'racao', 9999, current_date - 400);

  select * into v_ind from calcular_indicadores(v_prop_ind, current_date);

  if v_ind.total_animais <> 6 then
    raise exception 'FALHOU [indicadores]: total_animais esperado 6 (4 vacas + 2 crias vivas), veio %', v_ind.total_animais;
  end if;
  if v_ind.matrizes <> 3 or v_ind.vacas_lactacao <> 2 or v_ind.novilhas <> 1 or v_ind.bezerras <> 1 then
    raise exception 'FALHOU [indicadores]: rebanho errado (matrizes %, lactação %, novilhas %, bezerras %)',
      v_ind.matrizes, v_ind.vacas_lactacao, v_ind.novilhas, v_ind.bezerras;
  end if;
  if v_ind.litros_vaca_dia <> 17.33 then
    raise exception 'FALHOU [indicadores]: litros_vaca_dia esperado 17.33, veio %', v_ind.litros_vaca_dia;
  end if;
  if v_ind.producao_dia <> 34.7 then
    raise exception 'FALHOU [indicadores]: producao_dia esperado 34.7, veio %', v_ind.producao_dia;
  end if;
  if v_ind.receita_mensal <> 3000 or v_ind.despesa_mensal <> 2000 then
    raise exception 'FALHOU [indicadores]: médias mensais erradas (receita %, despesa %)',
      v_ind.receita_mensal, v_ind.despesa_mensal;
  end if;
  if v_ind.custo_litro <> 1.92 then
    raise exception 'FALHOU [indicadores]: custo_litro esperado 1.92 (2000 / (34.7 × 30)), veio %', v_ind.custo_litro;
  end if;

  -- fazenda sem nenhum lançamento: indicadores de leite e dinheiro vêm nulos, não zero
  select * into v_ind from calcular_indicadores(v_prop_ind, current_date - 1000);
  if v_ind.litros_vaca_dia is not null or v_ind.custo_litro is not null or v_ind.receita_mensal is not null then
    raise exception 'FALHOU [indicadores]: sem dados no período, leite/dinheiro deveriam ser nulos';
  end if;

  begin
    perform sugerir_linha_base(v_prop_ind, current_date);
    raise exception 'FALHOU [sugerir_linha_base]: deveria exigir gestor';
  exception when others then
    if sqlerrm not ilike '%gestor%' then
      raise exception 'FALHOU [sugerir_linha_base]: erro inesperado: %', sqlerrm;
    end if;
  end;

  insert into gestores (usuario_id) values (v_usuario_id) on conflict do nothing;
  if (select litros_vaca_dia from sugerir_linha_base(v_prop_ind, current_date)) <> 17.33 then
    raise exception 'FALHOU [sugerir_linha_base]: deveria devolver o mesmo cálculo de calcular_indicadores';
  end if;

  insert into adesoes_programa (propriedade_id, data_adesao, litros_vaca_dia)
  values (v_prop_ind, current_date - 1, 12);
  if (select litros_vaca_dia from indicadores_atuais_programa() where propriedade_id = v_prop_ind) <> 17.33 then
    raise exception 'FALHOU [indicadores_atuais_programa]: deveria trazer o valor de hoje da fazenda que aderiu';
  end if;

  -- ============================================================
  -- acesso de técnicos (0023)
  -- ============================================================

  -- o usuário de teste é produtor de v_propriedade_id (papel default); começa sem ser gestor
  delete from gestores where usuario_id = v_usuario_id;

  insert into auth.users (id, email, raw_user_meta_data)
  values (gen_random_uuid(), '__tecnico_teste__@exemplo.invalid', '{"nome": "Técnico Teste"}')
  returning id into v_tecnico_id;

  perform vincular_tecnico(v_propriedade_id, '  __TECNICO_TESTE__@exemplo.invalid ');
  if not exists (
    select 1 from usuarios_propriedades
    where usuario_id = v_tecnico_id and propriedade_id = v_propriedade_id and papel = 'tecnico'
  ) then
    raise exception 'FALHOU [vincular_tecnico]: produtor deveria vincular pelo e-mail (sem diferenciar maiúscula/espaço)';
  end if;

  begin
    perform vincular_tecnico(v_propriedade_id, '__tecnico_teste__@exemplo.invalid');
    raise exception 'FALHOU [vincular_tecnico]: vínculo repetido deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%já tem acesso%' then
      raise exception 'FALHOU [vincular_tecnico]: erro inesperado no repetido: %', sqlerrm;
    end if;
  end;

  begin
    perform vincular_tecnico(v_propriedade_id, '__ninguem__@exemplo.invalid');
    raise exception 'FALHOU [vincular_tecnico]: e-mail sem conta deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%Não existe conta%' then
      raise exception 'FALHOU [vincular_tecnico]: erro inesperado no e-mail sem conta: %', sqlerrm;
    end if;
  end;

  select count(*) into v_qtd from listar_acessos_propriedade(v_propriedade_id);
  if v_qtd <> 2 then
    raise exception 'FALHOU [listar_acessos_propriedade]: esperava 2 acessos (produtor + técnico), veio %', v_qtd;
  end if;
  if (select papel from listar_acessos_propriedade(v_propriedade_id) limit 1) <> 'produtor' then
    raise exception 'FALHOU [listar_acessos_propriedade]: o produtor deveria vir primeiro';
  end if;
  if (select nome from listar_acessos_propriedade(v_propriedade_id) where usuario_id = v_tecnico_id) <> 'Técnico Teste' then
    raise exception 'FALHOU [listar_acessos_propriedade]: nome do técnico deveria vir do metadata';
  end if;

  -- logado como o técnico: enxerga os acessos, mas não concede nem remove
  perform set_config('request.jwt.claim.sub', v_tecnico_id::text, true);

  select count(*) into v_qtd from listar_acessos_propriedade(v_propriedade_id);
  if v_qtd <> 2 then
    raise exception 'FALHOU [listar_acessos_propriedade]: técnico vinculado deveria ver os acessos da fazenda';
  end if;

  begin
    perform desvincular_tecnico(v_propriedade_id, v_tecnico_id);
    raise exception 'FALHOU [desvincular_tecnico]: técnico não deveria remover acesso';
  exception when others then
    if sqlerrm not ilike '%Só o produtor%' then
      raise exception 'FALHOU [desvincular_tecnico]: erro inesperado pro técnico: %', sqlerrm;
    end if;
  end;

  begin
    perform listar_acessos_propriedade(v_prop_ind);
    raise exception 'FALHOU [listar_acessos_propriedade]: técnico sem vínculo não deveria ver outra fazenda';
  exception when others then
    if sqlerrm not ilike '%sem acesso%' then
      raise exception 'FALHOU [listar_acessos_propriedade]: erro inesperado sem vínculo: %', sqlerrm;
    end if;
  end;

  perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

  -- fazenda onde o usuário não é produtor: só o gestor consegue vincular
  insert into propriedades (nome_propriedade, nome_produtor)
  values ('__teste_rpc_sem_produtor__', '__teste_rpc__')
  returning id into v_prop_sem;

  begin
    perform vincular_tecnico(v_prop_sem, '__tecnico_teste__@exemplo.invalid');
    raise exception 'FALHOU [vincular_tecnico]: sem ser produtor da fazenda nem gestor deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%Só o produtor%' then
      raise exception 'FALHOU [vincular_tecnico]: erro inesperado sem permissão: %', sqlerrm;
    end if;
  end;

  insert into gestores (usuario_id) values (v_usuario_id);
  perform vincular_tecnico(v_prop_sem, '__tecnico_teste__@exemplo.invalid');
  if not exists (
    select 1 from acessos_todas_fazendas()
    where propriedade_id = v_prop_sem and usuario_id = v_tecnico_id and papel = 'tecnico'
  ) then
    raise exception 'FALHOU [acessos_todas_fazendas]: gestor deveria vincular e ver o técnico em qualquer fazenda';
  end if;

  perform desvincular_tecnico(v_prop_sem, v_tecnico_id);
  if exists (select 1 from usuarios_propriedades where usuario_id = v_tecnico_id and propriedade_id = v_prop_sem) then
    raise exception 'FALHOU [desvincular_tecnico]: vínculo deveria ter sido removido';
  end if;

  begin
    perform desvincular_tecnico(v_propriedade_id, v_usuario_id);
    raise exception 'FALHOU [desvincular_tecnico]: não deveria remover vínculo de produtor';
  exception when others then
    if sqlerrm not ilike '%não tem acesso%' then
      raise exception 'FALHOU [desvincular_tecnico]: erro inesperado ao tentar remover produtor: %', sqlerrm;
    end if;
  end;
  if not exists (select 1 from usuarios_propriedades where usuario_id = v_usuario_id and propriedade_id = v_propriedade_id) then
    raise exception 'FALHOU [desvincular_tecnico]: vínculo de produtor foi apagado';
  end if;

  -- ============================================================
  -- telefone normalizado e identificação pelo bot (0024)
  -- ============================================================

  if _telefone_normalizado('(85) 99814-9317') <> '5585998149317'
     or _telefone_normalizado('558598149317@s.whatsapp.net') <> '558598149317' then
    raise exception 'FALHOU [_telefone_normalizado]: deveria deixar só dígitos com 55';
  end if;
  if _telefone_chave('(85) 99814-9317') <> _telefone_chave('558598149317@s.whatsapp.net') then
    raise exception 'FALHOU [_telefone_chave]: com e sem o nono dígito deveriam ser o mesmo número';
  end if;

  insert into usuarios_whatsapp (propriedade_id, telefone) values (v_propriedade_id, '(99) 9 0000-0001');
  if not exists (select 1 from usuarios_whatsapp where telefone = '5599900000001') then
    raise exception 'FALHOU [usuarios_whatsapp]: telefone deveria ser gravado normalizado';
  end if;

  if (bot_identificar_usuario('559900000001@s.whatsapp.net')->>'propriedade_id')::uuid is distinct from v_propriedade_id then
    raise exception 'FALHOU [bot_identificar_usuario]: deveria achar o número sem o nono dígito do WhatsApp';
  end if;
  if _propriedade_do_telefone('559900000001@s.whatsapp.net') is distinct from v_propriedade_id then
    raise exception 'FALHOU [_propriedade_do_telefone]: deveria achar o número sem o nono dígito do WhatsApp';
  end if;
  if bot_identificar_usuario('550000000000@s.whatsapp.net') <> '{}'::jsonb then
    raise exception 'FALHOU [bot_identificar_usuario]: número desconhecido deveria devolver {}';
  end if;

  begin
    insert into usuarios_whatsapp (propriedade_id, telefone) values (v_prop_ind, '99 90000-0001');
    raise exception 'FALHOU [usuarios_whatsapp]: o mesmo número escrito de outro jeito deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%já está cadastrado%' then
      raise exception 'FALHOU [usuarios_whatsapp]: erro inesperado no duplicado: %', sqlerrm;
    end if;
  end;

  begin
    insert into usuarios_whatsapp (propriedade_id, telefone) values (v_prop_ind, '9999-0001');
    raise exception 'FALHOU [usuarios_whatsapp]: número sem DDD deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%inválido%' then
      raise exception 'FALHOU [usuarios_whatsapp]: erro inesperado no número sem DDD: %', sqlerrm;
    end if;
  end;

  -- ============================================================
  -- status reprodutivo derivado das coberturas (0024)
  -- ============================================================

  insert into vacas (propriedade_id, numero_identificacao, status_produtivo, status_reprodutivo)
  values (v_propriedade_id, 90001, 'novilha', 'vazia')
  returning id into v_vaca_status;

  insert into coberturas (vaca_id, data_cobertura) values (v_vaca_status, current_date - 40)
  returning id into v_cob_status;
  if (select status_reprodutivo from vacas where id = v_vaca_status) <> 'vazia_em_servico' then
    raise exception 'FALHOU [status_reprodutivo]: cobertura pendente deveria deixar a vaca em serviço';
  end if;

  update coberturas set diagnostico_prenhez = 'positivo' where id = v_cob_status;
  if (select status_reprodutivo from vacas where id = v_vaca_status) <> 'prenhe' then
    raise exception 'FALHOU [status_reprodutivo]: diagnóstico positivo deveria deixar a vaca prenhe';
  end if;

  -- parto ativo depois da cobertura: a cobertura antiga não conta mais
  insert into partos (vaca_id, data_parto, ativa) values (v_vaca_status, current_date - 5, true);
  insert into coberturas (vaca_id, data_cobertura) values (v_vaca_status, current_date - 1)
  returning id into v_cob_status;
  if (select status_reprodutivo from vacas where id = v_vaca_status) <> 'vazia_em_servico' then
    raise exception 'FALHOU [status_reprodutivo]: cobertura nova depois do parto deveria deixar em serviço';
  end if;

  update coberturas set diagnostico_prenhez = 'negativo' where id = v_cob_status;
  if (select status_reprodutivo from vacas where id = v_vaca_status) <> 'vazia' then
    raise exception 'FALHOU [status_reprodutivo]: diagnóstico negativo deveria deixar a vaca vazia';
  end if;

  update coberturas set diagnostico_prenhez = 'positivo' where id = v_cob_status;
  delete from coberturas where id = v_cob_status;
  if (select status_reprodutivo from vacas where id = v_vaca_status) <> 'vazia' then
    raise exception 'FALHOU [status_reprodutivo]: sem cobertura na lactação atual deveria voltar pra vazia (a anterior ao parto não conta)';
  end if;

  -- ============================================================
  -- bot: leite, diagnóstico, vacas e financeiro pelo banco (0025)
  -- ============================================================

  if _fmt_reais(1234.5) <> 'R$ 1.234,50' or _fmt_num(12.0) <> '12' or _fmt_num(12.5) <> '12,5' then
    raise exception 'FALHOU [formatação]: veio % / % / %', _fmt_reais(1234.5), _fmt_num(12.0), _fmt_num(12.5);
  end if;

  insert into vacas (propriedade_id, numero_identificacao, status_produtivo, status_reprodutivo)
  values (v_propriedade_id, 90002, 'lactacao', 'vazia')
  returning id into v_vaca_bot;
  insert into partos (vaca_id, data_parto, ativa) values (v_vaca_bot, _hoje_fazenda() - 10, true);

  v_bot := bot_registrar_leite('5500000000001@s.whatsapp.net', 90002, 12.5, _hoje_fazenda(), 'manhã');
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%12,5 L%manhã%' then
    raise exception 'FALHOU [bot_registrar_leite]: deveria registrar com o período (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_leite('5500000000001', 90002, 10, _hoje_fazenda(), 'manha');
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%já existe lançamento%' then
    raise exception 'FALHOU [bot_registrar_leite]: mesma ordenha no mesmo dia deveria ser recusada (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_leite('5500000000001', 90002, 8, _hoje_fazenda(), 'tarde');
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%Total da vaca no dia: 20,5 L%' then
    raise exception 'FALHOU [bot_registrar_leite]: segunda ordenha deveria somar o total do dia (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_leite('5500000000001', 90002, 8, _hoje_fazenda() + 2, null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%ainda não chegou%' then
    raise exception 'FALHOU [bot_registrar_leite]: data futura deveria ser recusada (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_leite('5500000000001', 90002, 8, _hoje_fazenda() - 20, null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%anterior ao parto%' then
    raise exception 'FALHOU [bot_registrar_leite]: data antes do parto deveria ser recusada (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_leite('5500000000001', 90002, null, _hoje_fazenda(), null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%quantos litros%' then
    raise exception 'FALHOU [bot_registrar_leite]: sem litros deveria perguntar (veio %)', v_bot;
  end if;

  v_bot := bot_corrigir_leite('5500000000001', 90002, _hoje_fazenda(), null, 9);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%2 lançamentos%' then
    raise exception 'FALHOU [bot_corrigir_leite]: duas ordenhas sem período deveria perguntar qual (veio %)', v_bot;
  end if;

  v_bot := bot_corrigir_leite('5500000000001', 90002, _hoje_fazenda(), 'tarde', 9);
  if not (v_bot->>'ok')::boolean
     or (select litros from controle_leite where vaca_id = v_vaca_bot and periodo = 'tarde') <> 9
     or (select litros from controle_leite where vaca_id = v_vaca_bot and periodo = 'manha') <> 12.5 then
    raise exception 'FALHOU [bot_corrigir_leite]: deveria corrigir só a ordenha da tarde (veio %)', v_bot;
  end if;

  v_alvo_bot := bot_localizar_leite_exclusao('5500000000001', 90002, _hoje_fazenda(), 'manha');
  if not (v_alvo_bot->>'ok')::boolean or v_alvo_bot->>'mensagem' not ilike 'Confirma excluir%' then
    raise exception 'FALHOU [bot_localizar_leite_exclusao]: deveria achar a ordenha da manhã (veio %)', v_alvo_bot;
  end if;
  if not exists (select 1 from controle_leite where id = (v_alvo_bot->>'registro_id')::uuid) then
    raise exception 'FALHOU [bot_localizar_leite_exclusao]: não pode apagar nada antes da confirmação';
  end if;

  v_bot := bot_excluir_leite('5599999999999', (v_alvo_bot->>'registro_id')::uuid);
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_excluir_leite]: telefone de fora da fazenda não pode apagar';
  end if;

  v_bot := bot_excluir_leite('5500000000001', (v_alvo_bot->>'registro_id')::uuid);
  if not (v_bot->>'ok')::boolean or exists (select 1 from controle_leite where id = (v_alvo_bot->>'registro_id')::uuid) then
    raise exception 'FALHOU [bot_excluir_leite]: deveria apagar depois da confirmação (veio %)', v_bot;
  end if;
  v_bot := bot_excluir_leite('5500000000001', (v_alvo_bot->>'registro_id')::uuid);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%não existe mais%' then
    raise exception 'FALHOU [bot_excluir_leite]: apagar de novo deveria avisar (veio %)', v_bot;
  end if;

  -- site: registrar_leite passa a gravar o período
  perform registrar_leite(v_vaca_bot, 15, _hoje_fazenda() - 1, 'dia_inteiro');
  if not exists (select 1 from controle_leite where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 1 and periodo = 'dia_inteiro') then
    raise exception 'FALHOU [registrar_leite]: deveria gravar o período';
  end if;

  v_bot := bot_diagnosticar_prenhez('5500000000001', 90002, 'positivo');
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%não tem cobertura%' then
    raise exception 'FALHOU [bot_diagnosticar_prenhez]: sem cobertura deveria avisar (veio %)', v_bot;
  end if;

  insert into coberturas (vaca_id, data_cobertura) values (v_vaca_bot, _hoje_fazenda() - 3);
  v_bot := bot_diagnosticar_prenhez('5500000000001', 90002, 'talvez');
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_diagnosticar_prenhez]: resultado inválido deveria ser recusado';
  end if;

  v_bot := bot_diagnosticar_prenhez('5500000000001', 90002, 'positivo');
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%Parto previsto%'
     or (select status_reprodutivo from vacas where id = v_vaca_bot) <> 'prenhe' then
    raise exception 'FALHOU [bot_diagnosticar_prenhez]: positivo deveria deixar a vaca prenhe e prever o parto (veio %)', v_bot;
  end if;

  -- cadastro: número automático considera os bezerros (antes o bot olhava só as vacas)
  insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_bot, 90010, 'femea', _hoje_fazenda() - 10);

  v_bot := bot_cadastrar_vaca('5500000000001', null, null, null, null, null);
  v_num_auto := (v_bot->>'numero')::integer;
  if not (v_bot->>'ok')::boolean or v_num_auto <= 90010 then
    raise exception 'FALHOU [bot_cadastrar_vaca]: número automático deveria passar do maior bezerro (veio %)', v_bot;
  end if;

  v_bot := bot_cadastrar_vaca('5500000000001', 90002, null, null, null, null);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%já está cadastrada%' then
    raise exception 'FALHOU [bot_cadastrar_vaca]: número repetido deveria avisar (veio %)', v_bot;
  end if;

  v_bot := bot_cadastrar_vaca('5500000000001', 90010, 90002, 'nascida', null, null);
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%vinculada ao registro de nascimento%'
     or (select vaca_id_gerada from bezerros where propriedade_id = v_propriedade_id and numero_identificacao = 90010) is null then
    raise exception 'FALHOU [bot_cadastrar_vaca]: filha deveria ser vinculada ao bezerro (veio %)', v_bot;
  end if;

  v_bot := bot_cadastrar_vaca('5500000000001', 90020, 90002, 'comprada', null, null);
  if not (v_bot->>'ok')::boolean
     or (select mae_id from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 90020) is not null then
    raise exception 'FALHOU [bot_cadastrar_vaca]: vaca comprada não deveria ganhar mãe (veio %)', v_bot;
  end if;

  v_bot := bot_atualizar_vaca('5500000000001', 90020, 'seca', null);
  if not (v_bot->>'ok')::boolean
     or (select status_produtivo from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 90020) <> 'seca' then
    raise exception 'FALHOU [bot_atualizar_vaca]: deveria marcar seca (veio %)', v_bot;
  end if;
  v_bot := bot_atualizar_vaca('5500000000001', 90020, null, null);
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_atualizar_vaca]: sem nada pra mudar deveria perguntar';
  end if;

  -- financeiro
  v_bot := bot_registrar_financeiro('5500000000001', 'despesa', 200, '  Ração ', null);
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%R$ 200,00%'
     or not exists (select 1 from financeiro where propriedade_id = v_propriedade_id and categoria = 'racao' and valor = 200) then
    raise exception 'FALHOU [bot_registrar_financeiro]: deveria gravar com categoria normalizada (veio %)', v_bot;
  end if;

  v_bot := bot_registrar_financeiro('5500000000001', 'talvez', 200, 'racao', null);
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_registrar_financeiro]: tipo inválido deveria ser recusado';
  end if;

  v_bot := bot_corrigir_financeiro('5500000000001', null, null, null, 250);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%categoria ou a data%' then
    raise exception 'FALHOU [bot_corrigir_financeiro]: sem categoria nem data deveria perguntar (veio %)', v_bot;
  end if;

  v_bot := bot_corrigir_financeiro('5500000000001', 'despesa', 'RAÇÃO', null, 250);
  if not (v_bot->>'ok')::boolean
     or not exists (select 1 from financeiro where propriedade_id = v_propriedade_id and categoria = 'racao' and valor = 250) then
    raise exception 'FALHOU [bot_corrigir_financeiro]: deveria corrigir o valor (veio %)', v_bot;
  end if;

  v_alvo_bot := bot_localizar_financeiro_exclusao('5500000000001', 'despesa', 'racao', _hoje_fazenda());
  if not (v_alvo_bot->>'ok')::boolean or v_alvo_bot->>'mensagem' not ilike 'Confirma excluir%' then
    raise exception 'FALHOU [bot_localizar_financeiro_exclusao]: deveria achar o lançamento (veio %)', v_alvo_bot;
  end if;

  v_bot := bot_excluir_financeiro('5500000000001', (v_alvo_bot->>'lancamento_id')::uuid);
  if not (v_bot->>'ok')::boolean or exists (select 1 from financeiro where id = (v_alvo_bot->>'lancamento_id')::uuid) then
    raise exception 'FALHOU [bot_excluir_financeiro]: deveria apagar depois da confirmação (veio %)', v_bot;
  end if;

  -- ============================================================
  -- pesagem do dia (0026)
  -- ============================================================

  v_bot := registrar_pesagem(v_propriedade_id, _hoje_fazenda() - 2, 'manha', jsonb_build_array(
    jsonb_build_object('vaca_id', v_vaca_bot, 'litros', 11),
    jsonb_build_object('vaca_id', gen_random_uuid(), 'litros', 5),
    jsonb_build_object('vaca_id', v_vaca_bot, 'litros', '')
  ));
  if (v_bot->>'salvos')::integer <> 1 or jsonb_array_length(v_bot->'erros') <> 1 then
    raise exception 'FALHOU [registrar_pesagem]: deveria salvar 1 e acusar a vaca de fora (veio %)', v_bot;
  end if;

  v_bot := registrar_pesagem(v_propriedade_id, _hoje_fazenda() - 2, 'manha',
    jsonb_build_array(jsonb_build_object('vaca_id', v_vaca_bot, 'litros', 13)));
  if (v_bot->>'corrigidos')::integer <> 1
     or (select litros from controle_leite where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 2 and periodo = 'manha') <> 13 then
    raise exception 'FALHOU [registrar_pesagem]: mesma ordenha deveria corrigir o valor (veio %)', v_bot;
  end if;

  v_bot := registrar_pesagem(v_propriedade_id, _hoje_fazenda() - 2, 'tarde',
    jsonb_build_array(jsonb_build_object('vaca_id', v_vaca_bot, 'litros', 500)));
  if jsonb_array_length(v_bot->'erros') <> 1 or (v_bot->'erros'->0->>'numero')::integer <> 90002 then
    raise exception 'FALHOU [registrar_pesagem]: litros absurdos deveriam voltar como erro da vaca (veio %)', v_bot;
  end if;

  begin
    perform registrar_pesagem(v_propriedade_id, _hoje_fazenda(), null, '[]'::jsonb);
    raise exception 'FALHOU [registrar_pesagem]: sem ordenha deveria ser recusada';
  exception when others then
    if sqlerrm not ilike '%escolha a ordenha%' then
      raise exception 'FALHOU [registrar_pesagem]: erro inesperado sem ordenha: %', sqlerrm;
    end if;
  end;

  -- ============================================================
  -- relatórios do bot no banco (0027)
  -- vaca 90002: parto há 10 dias; leite por dia = 9 (hoje), 15 (ontem), 13 (anteontem);
  -- cobertura positiva há 3 dias
  -- ============================================================

  v_alvo_bot := _indicadores_lactacao((select id from partos where vaca_id = v_vaca_bot and ativa));
  if round((v_alvo_bot->>'media')::numeric, 2) <> 12.33 or (v_alvo_bot->>'dias_pesados')::integer <> 3
     or (v_alvo_bot->>'dias_em_aberto')::integer <> 7 or not (v_alvo_bot->>'aberto_fechado')::boolean then
    raise exception 'FALHOU [_indicadores_lactacao]: média dos dias pesados / dias em aberto errados (veio %)', v_alvo_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "90002", "tipo_relatorio": "reprodutivo"}', '', false);
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%Vaca 90002%reprodução%'
     or v_bot->>'mensagem' not ilike '%Parto previsto%' or v_bot->>'mensagem' not ilike '%12,3 L/dia%' then
    raise exception 'FALHOU [bot_consultar]: relatório reprodutivo da vaca (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "90002", "tipo_relatorio": "geral"}', '', false);
  if v_bot->>'mensagem' not ilike '%— reprodução%' or v_bot->>'mensagem' not ilike '%— leite%' then
    raise exception 'FALHOU [bot_consultar]: "geral" de uma vaca deveria juntar leite e reprodução (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "99999"}', '', false);
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%não encontrei a vaca 99999%' then
    raise exception 'FALHOU [bot_consultar]: vaca inexistente (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "reprodutivo"}', '', false);
  if v_bot->>'mensagem' not ilike '%Reprodução do rebanho%' or v_bot->>'mensagem' not ilike '%Vaca 90002: parto em%' then
    raise exception 'FALHOU [bot_consultar]: reprodução do rebanho (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "reprodutivo"}', '', true);
  if v_bot->>'mensagem' not ilike 'Você tem%' or v_bot->>'mensagem' like '%*%' then
    raise exception 'FALHOU [bot_consultar]: versão em áudio deveria ser texto corrido (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "cadastro"}', '', false);
  if v_bot->>'mensagem' not ilike '%Rebanho%vacas%' then
    raise exception 'FALHOU [bot_consultar]: censo (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "leite"}', 'quanto deu de leite hoje', false);
  if v_bot->>'mensagem' not ilike 'Produção de hoje%' then
    raise exception 'FALHOU [bot_consultar]: produção de hoje (veio %)', v_bot;
  end if;

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{}', 'como está a produção', false);
  if v_bot->>'mensagem' not ilike '%Produção — mês atual e mês passado%' then
    raise exception 'FALHOU [bot_consultar]: produção no período padrão (veio %)', v_bot;
  end if;

  insert into financeiro (propriedade_id, tipo, categoria, valor, data)
  values (v_propriedade_id, 'receita', 'venda de leite', 300, _hoje_fazenda());
  v_bot := bot_consultar('5500000000001', 'consultar_financeiro', '{}', 'relatorio financeiro', false);
  if v_bot->>'mensagem' not ilike '%Receitas: R$ 300,00%' or v_bot->>'mensagem' not ilike '%receita - venda de leite%' then
    raise exception 'FALHOU [bot_consultar]: financeiro (veio %)', v_bot;
  end if;

  -- ============================================================
  -- alertas reprodutivos do gestor (0028)
  -- ============================================================

  -- novilha (sem parto): a pendente de 50 dias é a cobertura atual dela. Na 90001 não serviria —
  -- ela pariu há 5 dias e cobertura de antes do parto já não conta (0038).
  insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
  values (v_propriedade_id, 90950, 'novilha') returning id into v_cob_status;
  insert into coberturas (vaca_id, data_cobertura) values (v_cob_status, _hoje_fazenda() - 50);
  if not exists (
    select 1 from alertas_reprodutivos()
    where propriedade_id = v_propriedade_id and tipo = 'diagnostico_atrasado' and numero = 90950 and dias = 50
  ) then
    raise exception 'FALHOU [alertas_reprodutivos]: cobertura pendente há 50 dias deveria alertar';
  end if;
  if exists (
    select 1 from alertas_reprodutivos() where propriedade_id = v_propriedade_id and numero = 90002
  ) then
    raise exception 'FALHOU [alertas_reprodutivos]: vaca 90002 (prenhe há 3 dias) não deveria alertar';
  end if;

  -- ============================================================
  -- bezerra vira vaca (0029)
  -- ============================================================

  insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_bot, 90030, 'femea', _hoje_fazenda() - 400)
  returning id into v_cob_status;

  perform promover_bezerro(v_cob_status);
  if not exists (
    select 1 from vacas v join bezerros b on b.vaca_id_gerada = v.id
    where b.id = v_cob_status and v.numero_identificacao = 90030 and v.mae_id = v_vaca_bot and v.status_produtivo = 'novilha'
  ) then
    raise exception 'FALHOU [promover_bezerro]: deveria criar a novilha 90030 ligada à bezerra e à mãe';
  end if;

  begin
    perform promover_bezerro(v_cob_status);
    raise exception 'FALHOU [promover_bezerro]: promover de novo deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%já foi cadastrado como vaca%' then
      raise exception 'FALHOU [promover_bezerro]: erro inesperado ao repetir: %', sqlerrm;
    end if;
  end;

  insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_bot, 90031, 'macho', _hoje_fazenda() - 400)
  returning id into v_cob_status;
  begin
    perform promover_bezerro(v_cob_status);
    raise exception 'FALHOU [promover_bezerro]: macho não deveria virar vaca';
  exception when others then
    if sqlerrm not ilike '%só bezerras%' then
      raise exception 'FALHOU [promover_bezerro]: erro inesperado com macho: %', sqlerrm;
    end if;
  end;

  -- ============================================================
  -- autoria (0030)
  -- ============================================================

  perform registrar_leite(v_vaca_bot, 7, _hoje_fazenda() - 4, 'manha');
  if not exists (
    select 1 from controle_leite
    where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4
      and criado_por = v_usuario_id and criado_via = 'site'
  ) then
    raise exception 'FALHOU [autoria]: lançamento pelo site deveria guardar o usuário e a origem';
  end if;

  -- o bot roda com a service role, sem usuário logado
  perform set_config('request.jwt.claim.sub', '', true);
  v_bot := bot_registrar_leite('5500000000001', 90002, 6, _hoje_fazenda() - 4, 'tarde');
  perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  if not exists (
    select 1 from controle_leite
    where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4 and periodo = 'tarde'
      and criado_por is null and criado_via = 'whatsapp'
  ) then
    raise exception 'FALHOU [autoria]: lançamento pelo bot deveria ficar como whatsapp (veio %)', v_bot;
  end if;

  update controle_leite set litros = 8
  where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4 and periodo = 'tarde';
  if not exists (
    select 1 from controle_leite
    where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4 and periodo = 'tarde'
      and criado_via = 'whatsapp' and atualizado_por = v_usuario_id and atualizado_em is not null
  ) then
    raise exception 'FALHOU [autoria]: correção deveria guardar quem alterou sem mudar quem criou';
  end if;

  -- arquivamento da lactação leva período e autoria pro histórico
  insert into controle_leite_historico (id, vaca_id, parto_id, litros, data_controle, created_at)
  select id, vaca_id, parto_id, litros, data_controle, created_at
  from controle_leite where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4;
  if (select count(*) from controle_leite_historico
      where vaca_id = v_vaca_bot and data_controle = _hoje_fazenda() - 4 and periodo is not null and criado_via is not null) <> 2 then
    raise exception 'FALHOU [autoria]: histórico deveria receber período e autoria do lançamento';
  end if;

  -- ============================================================
  -- lembretes diários (0031) — a novilha 90950 tem cobertura pendente há 50 dias (teste de 0028)
  -- ============================================================

  if exists (select 1 from lembretes_do_dia() where propriedade_id = v_propriedade_id) then
    raise exception 'FALHOU [lembretes_do_dia]: fazenda com lembrete desligado não deveria receber';
  end if;

  update propriedades set lembretes_whatsapp = true where id = v_propriedade_id;
  if not exists (
    select 1 from lembretes_do_dia()
    where propriedade_id = v_propriedade_id
      and mensagem ilike '%Diagnóstico de prenhez: vaca 90950 (coberta há 50 dias)%'
  ) then
    raise exception 'FALHOU [lembretes_do_dia]: deveria lembrar do diagnóstico pendente (veio %)',
      (select mensagem from lembretes_do_dia() where propriedade_id = v_propriedade_id);
  end if;

  perform marcar_lembrete_enviado(v_propriedade_id);
  if exists (select 1 from lembretes_do_dia() where propriedade_id = v_propriedade_id) then
    raise exception 'FALHOU [lembretes_do_dia]: não deveria mandar duas vezes no mesmo dia';
  end if;

  -- ============================================================
  -- visitas técnicas (0032)
  -- ============================================================

  v_cob_status := (registrar_visita(v_propriedade_id, _hoje_fazenda(), 'Pasto bem manejado.',
    array['Fazer diagnóstico da vaca 90001', '  ', 'Ajustar sal mineral'])).id;
  if (select count(*) from recomendacoes where visita_id = v_cob_status) <> 2
     or (select autor_id from visitas where id = v_cob_status) <> v_usuario_id then
    raise exception 'FALHOU [registrar_visita]: deveria gravar a visita com 2 recomendações (ignorando a vazia) e o autor';
  end if;

  perform concluir_recomendacao((select id from recomendacoes where visita_id = v_cob_status and texto like 'Ajustar%'), true);
  if (select count(*) from recomendacoes where visita_id = v_cob_status and concluida_em is not null) <> 1 then
    raise exception 'FALHOU [concluir_recomendacao]: deveria marcar como feita';
  end if;

  begin
    perform registrar_visita(v_propriedade_id, _hoje_fazenda(), '  ', array['', ' ']);
    raise exception 'FALHOU [registrar_visita]: visita vazia deveria ser recusada';
  exception when others then
    if sqlerrm not ilike '%escreva as observações%' then
      raise exception 'FALHOU [registrar_visita]: erro inesperado na visita vazia: %', sqlerrm;
    end if;
  end;

  -- outro usuário (o técnico) não exclui a visita de quem registrou
  perform set_config('request.jwt.claim.sub', v_tecnico_id::text, true);
  begin
    perform excluir_visita(v_cob_status);
    raise exception 'FALHOU [excluir_visita]: só o autor deveria excluir';
  exception when others then
    if sqlerrm not ilike '%só quem registrou%' then
      raise exception 'FALHOU [excluir_visita]: erro inesperado: %', sqlerrm;
    end if;
  end;
  perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

  perform excluir_visita(v_cob_status);
  if exists (select 1 from recomendacoes where visita_id = v_cob_status) then
    raise exception 'FALHOU [excluir_visita]: deveria apagar a visita e as recomendações';
  end if;

  -- ============================================================
  -- lançamentos do campo sem internet (0035) — reenvio não duplica
  -- ============================================================

  -- vaca prenhe não recebe cobertura nova (0052): primeiro o diagnóstico negativo
  v_bot := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'cobertura',
    jsonb_build_object('vaca_id', v_vaca_bot, 'data', _hoje_fazenda() - 1, 'touro_texto', 'Touro Campo'));
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%está prenhe%' then
    raise exception 'FALHOU [0052]: cobertura em vaca prenhe deveria ser recusada (veio %)', v_bot;
  end if;
  perform bot_diagnosticar_prenhez('5500000000001', 90002, 'negativo');

  v_qtd := (select count(*) from coberturas where vaca_id = v_vaca_bot);
  v_cob_status := gen_random_uuid();
  v_bot := registrar_lancamento_campo(v_cob_status, v_propriedade_id, 'cobertura',
    jsonb_build_object('vaca_id', v_vaca_bot, 'data', _hoje_fazenda() - 1, 'touro_texto', 'Touro Campo'));
  if not (v_bot->>'ok')::boolean or (select count(*) from coberturas where vaca_id = v_vaca_bot) <> v_qtd + 1 then
    raise exception 'FALHOU [registrar_lancamento_campo]: cobertura deveria ser registrada (veio %)', v_bot;
  end if;

  v_bot := registrar_lancamento_campo(v_cob_status, v_propriedade_id, 'cobertura',
    jsonb_build_object('vaca_id', v_vaca_bot, 'data', _hoje_fazenda() - 1, 'touro_texto', 'Touro Campo'));
  if not (v_bot->>'repetido')::boolean or (select count(*) from coberturas where vaca_id = v_vaca_bot) <> v_qtd + 1 then
    raise exception 'FALHOU [registrar_lancamento_campo]: reenvio do mesmo lançamento não pode duplicar (veio %)', v_bot;
  end if;

  v_bot := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'diagnostico',
    jsonb_build_object('vaca_id', v_vaca_bot, 'resultado', 'positivo'));
  if not (v_bot->>'ok')::boolean
     or (select diagnostico_prenhez from coberturas where vaca_id = v_vaca_bot and touro_semen = 'Touro Campo') <> 'positivo' then
    raise exception 'FALHOU [registrar_lancamento_campo]: diagnóstico deveria ir na cobertura mais recente (veio %)', v_bot;
  end if;

  v_bot := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'parto',
    jsonb_build_object('vaca_id', (select id from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 90020),
                       'data', _hoje_fazenda(), 'sexo_bezerro', 'femea'));
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike 'Parto da vaca 90020%' then
    raise exception 'FALHOU [registrar_lancamento_campo]: parto deveria ser registrado (veio %)', v_bot;
  end if;

  v_bot := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'cobertura',
    jsonb_build_object('vaca_id', v_vaca_bot, 'data', _hoje_fazenda() + 3));
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%data da cobertura inválida%' then
    raise exception 'FALHOU [registrar_lancamento_campo]: data futura deveria voltar como recusa (veio %)', v_bot;
  end if;

  v_bot := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'cobertura',
    jsonb_build_object('vaca_id', gen_random_uuid(), 'data', _hoje_fazenda()));
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [registrar_lancamento_campo]: vaca de outra fazenda deveria ser recusada';
  end if;

  -- ============================================================
  -- WhatsApp: doses, lembretes e bezerra que vira vaca (0036)
  -- ============================================================

  insert into touros (nome, codigo) values ('Touro Ação', 'TA-01') returning id into v_cob_status;
  insert into entregas_doses (propriedade_id, touro_id, quantidade, data_entrega)
  values (v_propriedade_id, v_cob_status, 5, _hoje_fazenda() - 2);

  v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "doses"}', 'quantas doses eu tenho', false);
  if v_bot->>'mensagem' not ilike '%Aguardando você confirmar%Touro Ação%' then
    raise exception 'FALHOU [bot_consultar doses]: deveria mostrar a entrega pendente (veio %)', v_bot;
  end if;

  v_bot := bot_acao('5500000000001', 'confirmar_doses', '{"touro_semen": "touro acao"}');
  if not (v_bot->>'ok')::boolean
     or exists (select 1 from entregas_doses where touro_id = v_cob_status and recebido_em is null) then
    raise exception 'FALHOU [bot_acao confirmar_doses]: deveria confirmar a entrega do touro falado (veio %)', v_bot;
  end if;
  v_bot := bot_acao('5500000000001', 'confirmar_doses', '{"touro_semen": "touro acao"}');
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_acao confirmar_doses]: não há mais o que confirmar (veio %)', v_bot;
  end if;

  perform bot_acao('5500000000001', 'desligar_lembretes', '{}');
  if (select lembretes_whatsapp from propriedades where id = v_propriedade_id) then
    raise exception 'FALHOU [bot_acao]: desligar_lembretes deveria desligar';
  end if;
  -- lembretes pelo WhatsApp suspensos (0043): ligar não liga, só explica
  v_bot := bot_acao('5500000000001', 'ligar_lembretes', '{}');
  if (select lembretes_whatsapp from propriedades where id = v_propriedade_id)
     or v_bot->>'mensagem' not ilike '%ainda não estão disponíveis%' then
    raise exception 'FALHOU [bot_acao]: ligar_lembretes deveria responder que não está disponível (veio %)', v_bot;
  end if;

  insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento)
  values (v_propriedade_id, v_vaca_bot, 90040, 'femea', _hoje_fazenda() - 500);
  v_bot := bot_acao('5500000000001', 'promover_bezerro', '{"numero_bezerro": "90040"}');
  if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike 'Bezerra 90040 cadastrada como vaca%filha da vaca 90002%' then
    raise exception 'FALHOU [bot_acao promover_bezerro]: deveria cadastrar a bezerra como vaca (veio %)', v_bot;
  end if;
  v_bot := bot_acao('5500000000001', 'promover_bezerro', '{"numero_bezerro": "90031"}');
  if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%só bezerras%' then
    raise exception 'FALHOU [bot_acao promover_bezerro]: macho deveria ser recusado (veio %)', v_bot;
  end if;

  v_bot := bot_acao('5500000000001', 'voar', '{}');
  if (v_bot->>'ok')::boolean then
    raise exception 'FALHOU [bot_acao]: ação desconhecida deveria ser recusada';
  end if;

  -- ============================================================
  -- gestores pela tela (0037) — o usuário de teste é gestor desde a seção de técnicos
  -- ============================================================

  delete from gestores where usuario_id <> v_usuario_id;
  begin
    perform remover_gestor(v_usuario_id);
    raise exception 'FALHOU [remover_gestor]: não pode deixar o programa sem gestor';
  exception when others then
    if sqlerrm not ilike '%pelo menos um gestor%' then
      raise exception 'FALHOU [remover_gestor]: erro inesperado: %', sqlerrm;
    end if;
  end;

  perform adicionar_gestor('  __TECNICO_TESTE__@exemplo.invalid ');
  if (select count(*) from listar_gestores()) <> 2 then
    raise exception 'FALHOU [adicionar_gestor]: deveria virar 2 gestores';
  end if;
  begin
    perform adicionar_gestor('__ninguem__@exemplo.invalid');
    raise exception 'FALHOU [adicionar_gestor]: e-mail sem conta deveria ser recusado';
  exception when others then
    if sqlerrm not ilike '%Não existe conta%' then
      raise exception 'FALHOU [adicionar_gestor]: erro inesperado: %', sqlerrm;
    end if;
  end;

  -- quem não é gestor não mexe
  perform set_config('request.jwt.claim.sub', (select id::text from auth.users where email = '__tecnico_teste__@exemplo.invalid'), true);
  perform remover_gestor(v_usuario_id);
  perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  begin
    perform listar_gestores();
    raise exception 'FALHOU [listar_gestores]: quem deixou de ser gestor não deveria ver';
  exception when others then
    if sqlerrm not ilike '%Só o gestor%' then
      raise exception 'FALHOU [listar_gestores]: erro inesperado: %', sqlerrm;
    end if;
  end;

  -- ============================================================
  -- cobertura atual (0038): positiva de antes do parto ativo e pendente repetida não contam
  -- ============================================================

  declare
    v_vaca_velha uuid;
    v_vaca_dupla uuid;
  begin
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
    values (v_propriedade_id, 90901, 'lactacao') returning id into v_vaca_velha;
    -- positiva solta de 300 dias atrás (gestação que já terminou) e parto ativo depois dela
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez)
    values (v_vaca_velha, _hoje_fazenda() - 300, 'positivo');
    insert into partos (vaca_id, data_parto, ativa) values (v_vaca_velha, _hoje_fazenda() - 20, true);

    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
    values (v_propriedade_id, 90902, 'novilha') returning id into v_vaca_dupla;
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez)
    values (v_vaca_dupla, _hoje_fazenda() - 61, 'pendente'), (v_vaca_dupla, _hoje_fazenda() - 60, 'pendente');

    if exists (select 1 from coberturas_atuais where vaca_id = v_vaca_velha) then
      raise exception 'FALHOU [coberturas_atuais]: positiva de antes do parto ativo não deveria contar';
    end if;
    if (select count(*) from coberturas_atuais where vaca_id = v_vaca_dupla) <> 1 then
      raise exception 'FALHOU [coberturas_atuais]: deveria haver uma linha por vaca';
    end if;

    v_bot := bot_consultar('5500000000001', 'consultar_relatorio', '{"tipo_relatorio": "reprodutivo"}', '', false);
    if v_bot->>'mensagem' ilike '%Vaca 90901: parto em%' or v_bot->>'mensagem' ilike '%Vaca 90901: secar%' then
      raise exception 'FALHOU [_rel_reproducao_fazenda]: vaca vazia apareceu com parto/secagem (veio %)', v_bot;
    end if;
    if (length(v_bot->>'mensagem') - length(replace(v_bot->>'mensagem', 'Vaca 90902: coberta', ''))) / length('Vaca 90902: coberta') <> 1 then
      raise exception 'FALHOU [_rel_reproducao_fazenda]: vaca com duas pendentes deveria aparecer uma vez (veio %)', v_bot;
    end if;

    v_bot := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "90901", "tipo_relatorio": "reprodutivo"}', '', false);
    if v_bot->>'mensagem' ilike '%Parto previsto%' or v_bot->>'mensagem' not ilike '%Nenhuma cobertura nesta lactação%' then
      raise exception 'FALHOU [_rel_vaca_reproducao]: cobertura de antes do parto não deveria dar parto previsto (veio %)', v_bot;
    end if;

    if exists (select 1 from alertas_reprodutivos() where vaca_id = v_vaca_velha and tipo in ('secagem_atrasada', 'parto_atrasado')) then
      raise exception 'FALHOU [alertas_reprodutivos]: vaca vazia com alerta de secagem/parto';
    end if;
    if (select count(*) from alertas_reprodutivos() where vaca_id = v_vaca_dupla and tipo = 'diagnostico_atrasado') <> 1 then
      raise exception 'FALHOU [alertas_reprodutivos]: diagnóstico atrasado deveria aparecer uma vez por vaca';
    end if;
  end;

  -- ============================================================
  -- leite da lactação pela vaca/data e parto duplicado (0039)
  -- ============================================================

  declare
    v_vaca_lig uuid;
    v_parto_velho uuid;
    v_parto_novo uuid;
  begin
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
    values (v_propriedade_id, 90903, 'lactacao') returning id into v_vaca_lig;
    -- dado antigo: parto anterior só desativado (sem arquivar) e o leite novo ligado a ele
    insert into partos (vaca_id, data_parto, ativa) values (v_vaca_lig, _hoje_fazenda() - 400, false)
      returning id into v_parto_velho;
    insert into partos (vaca_id, data_parto, ativa) values (v_vaca_lig, _hoje_fazenda() - 30, true)
      returning id into v_parto_novo;
    insert into controle_leite (vaca_id, parto_id, litros, data_controle) values
      (v_vaca_lig, v_parto_velho, 99, _hoje_fazenda() - 50),  -- lactação anterior: não conta
      (v_vaca_lig, v_parto_velho, 20, _hoje_fazenda() - 10),  -- ligado ao parto velho, mas é desta lactação
      (v_vaca_lig, v_parto_novo, 10, _hoje_fazenda() - 5);
    v_alvo_bot := _indicadores_lactacao(v_parto_novo);
    if (v_alvo_bot->>'dias_pesados')::integer <> 2 or (v_alvo_bot->>'media')::numeric <> 15 then
      raise exception 'FALHOU [_indicadores_lactacao]: deveria contar o leite da vaca desde o parto (veio %)', v_alvo_bot;
    end if;

    begin
      insert into partos (vaca_id, data_parto, ativa) values (v_vaca_lig, _hoje_fazenda() - 20, true);
      raise exception 'FALHOU [parto duplicado]: parto 10 dias depois de outro deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já tem parto registrado em%' then
        raise exception 'FALHOU [parto duplicado]: erro inesperado: %', sqlerrm;
      end if;
    end;

    v_bot := bot_registrar_parto('5500000000001', 90903, _hoje_fazenda(), null, 'femea');
    if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%já tem parto registrado em%' then
      raise exception 'FALHOU [parto duplicado]: o bot deveria recusar com a mensagem (veio %)', v_bot;
    end if;

    -- vaca seca não recebe leite (0040), mesmo com o parto ativo
    update vacas set status_produtivo = 'seca' where id = v_vaca_lig;
    v_bot := bot_registrar_leite('5500000000001', 90903, 12, _hoje_fazenda(), 'manha');
    if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%está seca%' then
      raise exception 'FALHOU [vaca seca]: leite de vaca seca deveria ser recusado (veio %)', v_bot;
    end if;
    update vacas set status_produtivo = 'lactacao' where id = v_vaca_lig;
    v_bot := bot_registrar_leite('5500000000001', 90903, 12, _hoje_fazenda(), 'manha');
    if not (v_bot->>'ok')::boolean then
      raise exception 'FALHOU [vaca seca]: de volta à lactação deveria aceitar (veio %)', v_bot;
    end if;
  end;

  -- ============================================================
  -- ranking por período (0041): nos mesmos 30 dias, a mesma régua de calcular_indicadores
  -- ============================================================

  if (select litros_vaca_dia from indicadores_periodo(_hoje_fazenda() - 29, _hoje_fazenda()) where propriedade_id = v_propriedade_id)
     is distinct from (select litros_vaca_dia from calcular_indicadores(v_propriedade_id, _hoje_fazenda())) then
    raise exception 'FALHOU [indicadores_periodo]: L/vaca/dia de 30 dias deveria bater com calcular_indicadores (% x %)',
      (select litros_vaca_dia from indicadores_periodo(_hoje_fazenda() - 29, _hoje_fazenda()) where propriedade_id = v_propriedade_id),
      (select litros_vaca_dia from calcular_indicadores(v_propriedade_id, _hoje_fazenda()));
  end if;
  if exists (select 1 from indicadores_periodo(_hoje_fazenda(), _hoje_fazenda() - 1)) then
    raise exception 'FALHOU [indicadores_periodo]: período invertido deveria voltar vazio';
  end if;

  -- ============================================================
  -- gestor cadastra fazenda e libera produtor (0044)
  -- ============================================================

  declare
    v_faz uuid;
    v_tec uuid := (select id from auth.users where email = '__tecnico_teste__@exemplo.invalid');
  begin
    -- quem não é gestor não cadastra (a seção 0037 tirou o usuário de teste dos gestores)
    begin
      perform gestor_criar_fazenda('__faz_gestor__', 'Fulano');
      raise exception 'FALHOU [gestor_criar_fazenda]: não gestor deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%Só o gestor%' then raise exception 'FALHOU [gestor_criar_fazenda]: erro inesperado: %', sqlerrm; end if;
    end;

    insert into gestores (usuario_id) values (v_usuario_id) on conflict do nothing;
    delete from gestores where usuario_id = v_tec; -- virou gestor no teste de 0037
    v_faz := gestor_criar_fazenda(' __faz_gestor__ ', 'Fulano', 'Quixadá', 'ce', null, '(85) 99777-1234');
    if (select estado from propriedades where id = v_faz) <> 'CE'
       or (select telefone from usuarios_whatsapp where propriedade_id = v_faz) <> '5585997771234' then
      raise exception 'FALHOU [gestor_criar_fazenda]: fazenda/WhatsApp não gravados direito';
    end if;

    begin
      perform gestor_criar_fazenda('__FAZ_GESTOR__', 'Outro', 'quixadá');
      raise exception 'FALHOU [gestor_criar_fazenda]: nome repetido no mesmo município deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%Já existe a fazenda%' then raise exception 'FALHOU [gestor_criar_fazenda]: erro inesperado: %', sqlerrm; end if;
    end;

    begin
      perform gestor_criar_fazenda('__faz_sem_zap__', 'Beltrano', null, null, null, '123');
      raise exception 'FALHOU [gestor_criar_fazenda]: WhatsApp inválido deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%WhatsApp inválido%' then raise exception 'FALHOU [gestor_criar_fazenda]: erro inesperado: %', sqlerrm; end if;
    end;
    if exists (select 1 from propriedades where nome_propriedade = '__faz_sem_zap__') then
      raise exception 'FALHOU [gestor_criar_fazenda]: com WhatsApp inválido a fazenda não deveria ficar criada';
    end if;

    -- técnico vira produtor da fazenda nova; liberar de novo é recusado; gestor remove
    perform vincular_tecnico(v_faz, '__tecnico_teste__@exemplo.invalid');
    perform vincular_produtor(v_faz, '__TECNICO_TESTE__@exemplo.invalid');
    if (select papel from usuarios_propriedades where usuario_id = v_tec and propriedade_id = v_faz) <> 'produtor' then
      raise exception 'FALHOU [vincular_produtor]: técnico deveria passar a produtor';
    end if;
    begin
      perform vincular_produtor(v_faz, '__tecnico_teste__@exemplo.invalid');
      raise exception 'FALHOU [vincular_produtor]: liberar de novo deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já é produtor%' then raise exception 'FALHOU [vincular_produtor]: erro inesperado: %', sqlerrm; end if;
    end;
    perform desvincular_produtor(v_faz, v_tec);
    if exists (select 1 from usuarios_propriedades where usuario_id = v_tec and propriedade_id = v_faz) then
      raise exception 'FALHOU [desvincular_produtor]: o vínculo deveria sair';
    end if;
  end;

  -- ============================================================
  -- importação do rebanho por planilha (0045)
  -- ============================================================

  declare
    v_imp uuid;
    v_res jsonb;
    v_dados jsonb;
    v_h date := _hoje_fazenda();
  begin
    insert into propriedades (nome_propriedade, nome_produtor) values ('__importacao__', 'x') returning id into v_imp;
    insert into usuarios_propriedades (usuario_id, propriedade_id, papel) values (v_usuario_id, v_imp, 'produtor');

    v_dados := jsonb_build_object(
      'vacas', jsonb_build_array(
        -- a mãe (2) vem DEPOIS da filha na planilha
        jsonb_build_object('linha', 2, 'numero', '1', 'nome', 'Mimosa', 'situacao', 'lactacao', 'numero_mae', '2',
          'data_parto', (v_h - 100)::text, 'bezerro_numero', '500', 'bezerro_sexo', 'femea',
          'data_cobertura', (v_h - 40)::text, 'touro', 'Tarzan', 'diagnostico', 'positivo'),
        jsonb_build_object('linha', 3, 'numero', '2', 'situacao', 'seca', 'data_parto', (v_h - 400)::text),
        jsonb_build_object('linha', 4, 'numero', '3', 'situacao', 'lactacao'),                       -- sem parto
        jsonb_build_object('linha', 5, 'numero', '1', 'situacao', 'novilha'),                        -- repetida
        jsonb_build_object('linha', 6, 'numero', '4', 'situacao', 'novilha', 'diagnostico', 'positivo') -- prenhe sem cobertura
      ),
      'bezerros', jsonb_build_array(
        jsonb_build_object('linha', 2, 'numero', '600', 'sexo', 'macho', 'data_nascimento', (v_h - 30)::text, 'numero_mae', '2'),
        jsonb_build_object('linha', 3, 'numero', '500', 'sexo', 'femea', 'data_nascimento', (v_h - 30)::text) -- número já usado
      ),
      'leite', jsonb_build_array(
        jsonb_build_object('linha', 2, 'numero_vaca', '1', 'data', (v_h - 5)::text, 'litros', '18.5', 'ordenha', 'manha'),
        jsonb_build_object('linha', 3, 'numero_vaca', '1', 'data', (v_h - 200)::text, 'litros', '10'),   -- antes do parto
        jsonb_build_object('linha', 4, 'numero_vaca', '1', 'data', (v_h - 5)::text, 'litros', '17', 'ordenha', 'manha') -- repetida
      )
    );

    v_res := importar_rebanho(v_imp, v_dados, 'validar');
    if (v_res->>'importado')::boolean or jsonb_array_length(v_res->'erros') <> 6
       or (v_res->'contagem'->>'vacas')::integer <> 2 or (v_res->'contagem'->>'leite')::integer <> 1 then
      raise exception 'FALHOU [importar_rebanho validar]: esperava 6 erros, 2 vacas e 1 leite ok (veio %)', v_res;
    end if;
    if exists (select 1 from vacas where propriedade_id = v_imp) then
      raise exception 'FALHOU [importar_rebanho validar]: a conferência não pode gravar nada';
    end if;

    v_res := importar_rebanho(v_imp, v_dados, 'importar');
    if (v_res->>'importado')::boolean or exists (select 1 from vacas where propriedade_id = v_imp) then
      raise exception 'FALHOU [importar_rebanho importar]: com erro, nada deveria ser gravado (veio %)', v_res;
    end if;

    v_res := importar_rebanho(v_imp, v_dados, 'importar_ok');
    if not (v_res->>'importado')::boolean then
      raise exception 'FALHOU [importar_rebanho importar_ok]: deveria gravar as linhas certas (veio %)', v_res;
    end if;
    if (select count(*) from vacas where propriedade_id = v_imp) <> 2
       or (select nome from vacas where propriedade_id = v_imp and numero_identificacao = 1) <> 'Mimosa'
       or (select status_reprodutivo from vacas where propriedade_id = v_imp and numero_identificacao = 1) <> 'prenhe'
       or (select m.numero_identificacao from vacas f join vacas m on m.id = f.mae_id
           where f.propriedade_id = v_imp and f.numero_identificacao = 1) <> 2
       or not exists (select 1 from bezerros where propriedade_id = v_imp and numero_identificacao = 500 and parto_id is not null)
       or not exists (select 1 from bezerros where propriedade_id = v_imp and numero_identificacao = 600)
       or (select count(*) from controle_leite c join vacas v on v.id = c.vaca_id where v.propriedade_id = v_imp) <> 1 then
      raise exception 'FALHOU [importar_rebanho importar_ok]: dados gravados errados';
    end if;
  end;

  -- ============================================================
  -- importação sem número: vaca/bezerro numerados sozinhos, mãe e leite por nome (0057)
  -- ============================================================

  declare
    v_imp uuid;
    v_res jsonb;
    v_dados jsonb;
    v_h date := _hoje_fazenda();
  begin
    insert into propriedades (nome_propriedade, nome_produtor) values ('__importacao_nomes__', 'x') returning id into v_imp;
    insert into usuarios_propriedades (usuario_id, propriedade_id, papel) values (v_usuario_id, v_imp, 'produtor');

    v_dados := jsonb_build_object(
      'vacas', jsonb_build_array(
        -- a mãe (Mimosa) vem DEPOIS da filha; as duas sem número
        jsonb_build_object('linha', 2, 'nome', 'Estrela', 'situacao', 'lactacao', 'numero_mae', 'mimosa',
          'data_parto', (v_h - 100)::text),
        jsonb_build_object('linha', 3, 'nome', 'Mimosa', 'situacao', 'seca', 'data_parto', (v_h - 400)::text),
        jsonb_build_object('linha', 4, 'numero', '7', 'nome', 'Jandira', 'situacao', 'novilha'),
        jsonb_build_object('linha', 5, 'nome', 'ESTRELA ', 'situacao', 'novilha'),   -- mesmo nome (maiúscula/espaço)
        jsonb_build_object('linha', 6, 'situacao', 'novilha')                         -- sem número e sem nome
      ),
      'bezerros', jsonb_build_array(
        jsonb_build_object('linha', 2, 'sexo', 'femea', 'data_nascimento', (v_h - 30)::text, 'numero_mae', 'estrela')
      ),
      'leite', jsonb_build_array(
        jsonb_build_object('linha', 2, 'numero_vaca', 'ESTRELA', 'data', (v_h - 5)::text, 'litros', '18,5'),
        jsonb_build_object('linha', 3, 'numero_vaca', 'Jandira', 'data', (v_h - 5)::text, 'litros', '10'),  -- novilha, sem parto
        jsonb_build_object('linha', 4, 'numero_vaca', 'Fantasma', 'data', (v_h - 5)::text, 'litros', '10')  -- não existe
      )
    );
    -- o leite da linha 2 usa vírgula decimal? o site já manda ponto; aqui o ponto vale
    v_dados := jsonb_set(v_dados, '{leite,0,litros}', '"18.5"');

    v_res := importar_rebanho(v_imp, v_dados, 'importar_ok');
    if not (v_res->>'importado')::boolean or jsonb_array_length(v_res->'erros') <> 4
       or jsonb_array_length(v_res->'numerados') <> 3 then
      raise exception 'FALHOU [0057]: esperava 4 erros e 3 números automáticos (veio %)', v_res;
    end if;
    -- as linhas com número entram primeiro: 7 é da Jandira, e os automáticos seguem (8, 9 e o bezerro 10)
    if (select numero_identificacao from vacas where propriedade_id = v_imp and nome = 'Estrela') <> 8
       or (select numero_identificacao from vacas where propriedade_id = v_imp and nome = 'Mimosa') <> 9
       or (select numero_identificacao from vacas where propriedade_id = v_imp and nome = 'Jandira') <> 7 then
      raise exception 'FALHOU [0057]: números automáticos fora do esperado (veio %)', v_res->'numerados';
    end if;
    if (select m.nome from vacas f join vacas m on m.id = f.mae_id
        where f.propriedade_id = v_imp and f.nome = 'Estrela') is distinct from 'Mimosa' then
      raise exception 'FALHOU [0057]: mãe por nome não ligou';
    end if;
    if not exists (select 1 from bezerros b join vacas m on m.id = b.mae_id
                   where b.propriedade_id = v_imp and b.numero_identificacao = 10 and m.nome = 'Estrela') then
      raise exception 'FALHOU [0057]: bezerro sem número deveria ser o 10, filho da Estrela';
    end if;
    if (select count(*) from controle_leite c join vacas v on v.id = c.vaca_id
        where v.propriedade_id = v_imp and v.nome = 'Estrela') <> 1 then
      raise exception 'FALHOU [0057]: leite por nome não gravou';
    end if;
    -- nome repetido que já existe na fazenda (dado antigo ou 2ª importação) também é recusado
    v_res := importar_rebanho(v_imp, jsonb_build_object('vacas', jsonb_build_array(
      jsonb_build_object('linha', 2, 'nome', 'mimosa', 'situacao', 'novilha'))), 'validar');
    if jsonb_array_length(v_res->'erros') <> 1 or v_res->'erros'->0->>'mensagem' not ilike '%já existe uma vaca chamada%' then
      raise exception 'FALHOU [0057]: nome já existente na fazenda deveria ser recusado (veio %)', v_res;
    end if;
    -- nome ambíguo (duas vacas, dado antigo) pede o número
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo, status_reprodutivo)
    values (v_imp, 50, 'Gêmea', 'novilha', 'vazia'), (v_imp, 51, 'gemea', 'novilha', 'vazia');
    v_res := importar_rebanho(v_imp, jsonb_build_object('bezerros', jsonb_build_array(
      jsonb_build_object('linha', 2, 'sexo', 'macho', 'data_nascimento', (v_h - 3)::text, 'numero_mae', 'GEMEA'))), 'validar');
    if jsonb_array_length(v_res->'erros') <> 1 or v_res->'erros'->0->>'mensagem' not ilike '%mais de uma vaca%' then
      raise exception 'FALHOU [0057]: nome ambíguo deveria pedir o número (veio %)', v_res;
    end if;
  end;

  -- ============================================================
  -- cadastro "Sou produtor" com WhatsApp que já é de uma fazenda (0046)
  -- ============================================================

  declare
    v_conta uuid;
  begin
    -- 85 99777-1234 é da fazenda criada pelo gestor no teste de 0044 (sem o 9 também tem que bater)
    insert into auth.users (id, email, raw_user_meta_data)
    values (gen_random_uuid(), '__produtor_zap__@exemplo.invalid',
            '{"nome_propriedade": "__duplicada__", "nome_produtor": "Fulano", "whatsapp": "(85) 9777-1234"}')
    returning id into v_conta;
    if exists (select 1 from propriedades where nome_propriedade = '__duplicada__')
       or exists (select 1 from usuarios_propriedades where usuario_id = v_conta) then
      raise exception 'FALHOU [cadastro com WhatsApp existente]: não deveria criar outra fazenda';
    end if;

    insert into auth.users (id, email, raw_user_meta_data)
    values (gen_random_uuid(), '__produtor_novo__@exemplo.invalid',
            '{"nome_propriedade": "__fazenda_nova__", "nome_produtor": "Beltrano", "whatsapp": "(88) 99555-0000"}')
    returning id into v_conta;
    if not exists (select 1 from usuarios_propriedades up join propriedades p on p.id = up.propriedade_id
                   where up.usuario_id = v_conta and p.nome_propriedade = '__fazenda_nova__') then
      raise exception 'FALHOU [cadastro de produtor novo]: deveria criar a fazenda';
    end if;
  end;

  -- ============================================================
  -- conta sem fazenda (Google) cadastra a própria fazenda (0047)
  -- ============================================================

  declare
    v_conta uuid;
    v_faz uuid;
  begin
    insert into auth.users (id, email) values (gen_random_uuid(), '__google__@exemplo.invalid') returning id into v_conta;
    perform set_config('request.jwt.claim.sub', v_conta::text, true);

    begin
      perform criar_minha_fazenda('__minha__', 'Sicrano', '(85) 99777-1234');
      raise exception 'FALHOU [criar_minha_fazenda]: WhatsApp de outra fazenda deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já está cadastrado numa fazenda%' then
        raise exception 'FALHOU [criar_minha_fazenda]: erro inesperado: %', sqlerrm;
      end if;
    end;

    v_faz := criar_minha_fazenda('__minha__', 'Sicrano', '(88) 98888-7777', 'Iguatu', 'ce');
    if not exists (select 1 from usuarios_propriedades where usuario_id = v_conta and propriedade_id = v_faz and papel = 'produtor')
       or (select telefone from usuarios_whatsapp where propriedade_id = v_faz) <> '5588988887777' then
      raise exception 'FALHOU [criar_minha_fazenda]: fazenda, vínculo ou WhatsApp não gravados';
    end if;

    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- entidades das entregas e localização no cadastro (0048)
  -- ============================================================

  declare
    v_ent uuid;
    v_conta uuid;
  begin
    -- o usuário de teste voltou a ser gestor no teste de 0044
    v_ent := gestor_salvar_entidade('  Associação do Riacho ', 'Maria', '(88) 99999-0000');
    if gestor_salvar_entidade('associação do riacho', null, '(88) 98888-1111') <> v_ent then
      raise exception 'FALHOU [gestor_salvar_entidade]: mesmo nome deveria achar a entidade existente';
    end if;
    if (select responsavel || '|' || telefone from entidades where id = v_ent) <> 'Maria|(88) 98888-1111' then
      raise exception 'FALHOU [gestor_salvar_entidade]: telefone novo deveria atualizar e responsável vazio manter';
    end if;

    insert into auth.users (id, email, raw_user_meta_data)
    values (gen_random_uuid(), '__produtor_gps__@exemplo.invalid',
            '{"nome_propriedade": "__com_gps__", "nome_produtor": "X", "whatsapp": "(88) 97777-6666", "latitude": "-5.123456", "longitude": "abc"}')
    returning id into v_conta;
    -- índices por entidade (0049): a fazenda de teste recebe 10 doses (2 kits) pela associação.
    -- Desde 0068 a entidade precisa ter recebido as doses antes de repassar.
    begin
      insert into entregas_doses (propriedade_id, touro_id, quantidade, data_entrega, entidade_id)
      values (v_propriedade_id, v_touro_id, 10, _hoje_fazenda(), v_ent);
      raise exception 'FALHOU [saldo da entidade]: entrega sem doses na entidade deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%não tem doses suficientes%' then raise exception 'FALHOU [saldo da entidade]: erro inesperado: %', sqlerrm; end if;
    end;
    insert into entregas_doses_entidade (entidade_id, touro_id, quantidade, data_entrega)
    values (v_ent, v_touro_id, 12, _hoje_fazenda());
    insert into entregas_doses (propriedade_id, touro_id, quantidade, data_entrega, entidade_id, kits, recebido_em)
    values (v_propriedade_id, v_touro_id, 10, _hoje_fazenda(), v_ent, 2, now());
    if (select fazendas from indicadores_entidades() where entidade_id = v_ent) <> 1
       or (select doses_recebidas from indicadores_entidades() where entidade_id = v_ent) <> 10
       or (select kits from indicadores_entidades() where entidade_id = v_ent) <> 2
       or (select producao_dia_media from indicadores_entidades() where entidade_id = v_ent)
          is distinct from (select round(producao_dia, 1) from calcular_indicadores(v_propriedade_id, _hoje_fazenda())) then
      raise exception 'FALHOU [indicadores_entidades]: veio %', (select row_to_json(x) from indicadores_entidades() x where entidade_id = v_ent);
    end if;

    -- CNPJ (0050): dígitos verificadores, sem repetir; entidade sem fazenda aparece com 0
    begin
      perform gestor_editar_entidade(null, 'Cooperativa Errada', '11.222.333/0001-80', null, null);
      raise exception 'FALHOU [cnpj]: dígito verificador errado deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%dígitos verificadores%' then raise exception 'FALHOU [cnpj]: erro inesperado: %', sqlerrm; end if;
    end;
    perform gestor_editar_entidade(v_ent, 'Associação do Riacho', '11.222.333/0001-81', 'Maria', '(88) 98888-1111');
    if (select cnpj from entidades where id = v_ent) <> '11222333000181' then
      raise exception 'FALHOU [cnpj]: deveria gravar só os dígitos';
    end if;
    begin
      perform gestor_editar_entidade(null, 'Outra', '11222333000181', null, null);
      raise exception 'FALHOU [cnpj]: CNPJ repetido deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já está cadastrado%' then raise exception 'FALHOU [cnpj]: erro inesperado: %', sqlerrm; end if;
    end;
    if gestor_salvar_entidade('nome diferente', null, null, '11222333000181') <> v_ent then
      raise exception 'FALHOU [gestor_salvar_entidade]: deveria achar a entidade pelo CNPJ';
    end if;
    perform gestor_editar_entidade(null, 'Sindicato Sem Fazenda', null, null, null);
    if (select fazendas from indicadores_entidades() where entidade_nome = 'Sindicato Sem Fazenda') <> 0 then
      raise exception 'FALHOU [indicadores_entidades]: entidade sem fazenda deveria aparecer com 0';
    end if;

    -- kits e doses pela entidade (0068)
    if (select saldo from saldo_doses_entidade where entidade_id = v_ent and touro_id = v_touro_id) <> 2 then
      raise exception 'FALHOU [saldo_doses_entidade]: 12 recebidas - 10 repassadas deveria dar 2';
    end if;
    begin
      update entregas_doses set quantidade = 13 where entidade_id = v_ent and touro_id = v_touro_id;
      raise exception 'FALHOU [saldo da entidade]: aumentar a entrega além do saldo deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%não tem doses suficientes%' then raise exception 'FALHOU [saldo da entidade]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      delete from entregas_doses_entidade where entidade_id = v_ent;
      raise exception 'FALHOU [doses da entidade]: apagar doses já repassadas deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já foram repassadas%' then raise exception 'FALHOU [doses da entidade]: erro inesperado: %', sqlerrm; end if;
    end;
    insert into kits_inseminacao (entidade_id, patrimonio, processo) values (v_ent, '__999.001-1', 'teste');
    begin
      update kits_inseminacao set propriedade_id = v_propriedade_id, tecnico_id = v_usuario_id, cedido_em = _hoje_fazenda()
      where patrimonio = '__999.001-1';
      raise exception 'FALHOU [kits]: kit com fazenda e técnico ao mesmo tempo deveria ser recusado';
    exception when check_violation then null;
    end;
    begin
      insert into kits_inseminacao (entidade_id, patrimonio) values (v_ent, '__999.001-1');
      raise exception 'FALHOU [kits]: patrimônio repetido deveria ser recusado';
    exception when unique_violation then null;
    end;

    -- kit cedido leva as doses (0069): uma entrega por touro da composição, uma vez só por kit
    -- na produção a composição já tem o kit real (CODEVASF): o teste usa só o touro de teste
    -- (o arquivo termina em rollback, a composição real volta)
    delete from kit_composicao;
    insert into kit_composicao (touro_id, doses) values (v_touro_id, 2);
    if gestor_ceder_kit((select id from kits_inseminacao where patrimonio = '__999.001-1'),
                        v_propriedade_id, null, _hoje_fazenda(), null, true) <> 2 then
      raise exception 'FALHOU [gestor_ceder_kit]: deveria entregar as 2 doses da composição';
    end if;
    if (select count(*) from entregas_doses e join kits_inseminacao k on k.id = e.kit_id
        where k.patrimonio = '__999.001-1' and e.propriedade_id = v_propriedade_id and e.quantidade = 2) <> 1
       or (select propriedade_id from kits_inseminacao where patrimonio = '__999.001-1') <> v_propriedade_id
       or (select saldo from saldo_doses_entidade where entidade_id = v_ent and touro_id = v_touro_id) <> 0 then
      raise exception 'FALHOU [gestor_ceder_kit]: cessão + entrega + saldo da entidade não bateram';
    end if;
    begin
      perform gestor_ceder_kit((select id from kits_inseminacao where patrimonio = '__999.001-1'),
                               v_propriedade_id, null, _hoje_fazenda(), null, true);
      raise exception 'FALHOU [gestor_ceder_kit]: doses do mesmo kit não podem ser entregues duas vezes';
    exception when others then
      if sqlerrm not ilike '%já foram entregues%' then raise exception 'FALHOU [gestor_ceder_kit]: erro inesperado: %', sqlerrm; end if;
    end;
    insert into kits_inseminacao (entidade_id, patrimonio) values (v_ent, '__999.002-2');
    begin
      perform gestor_ceder_kit((select id from kits_inseminacao where patrimonio = '__999.002-2'),
                               v_propriedade_id, null, _hoje_fazenda(), null, true);
      raise exception 'FALHOU [gestor_ceder_kit]: sem saldo na entidade deveria recusar';
    exception when others then
      if sqlerrm not ilike '%não tem doses suficientes%' then raise exception 'FALHOU [gestor_ceder_kit]: erro inesperado: %', sqlerrm; end if;
    end;
    if (select propriedade_id from kits_inseminacao where patrimonio = '__999.002-2') is not null then
      raise exception 'FALHOU [gestor_ceder_kit]: entrega recusada não pode deixar o kit cedido';
    end if;
    if gestor_ceder_kit((select id from kits_inseminacao where patrimonio = '__999.002-2'),
                        v_propriedade_id, null, _hoje_fazenda(), null, false) <> 0 then
      raise exception 'FALHOU [gestor_ceder_kit]: cessão sem doses deveria devolver 0';
    end if;

    if (select latitude from propriedades where nome_propriedade = '__com_gps__') <> -5.123456
       or (select longitude from propriedades where nome_propriedade = '__com_gps__') is not null then
      raise exception 'FALHOU [cadastro com localização]: latitude deveria gravar e longitude inválida ficar vazia';
    end if;
  end;

  -- diagnóstico só na cobertura atual (0051): cobertura que já virou parto ou com o parto previsto
  -- no passado não recebe positivo
  declare
    v_vaca_a uuid;
    v_vaca_b uuid;
    v_cob uuid;
    v_r jsonb;
  begin
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 91001, 'lactacao') returning id into v_vaca_a;
    insert into coberturas (vaca_id, data_cobertura) values (v_vaca_a, _hoje_fazenda() - 400) returning id into v_cob;
    insert into partos (vaca_id, data_parto) values (v_vaca_a, _hoje_fazenda() - 117);
    v_r := bot_diagnosticar_prenhez('5500000000001', 91001, 'positivo');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%depois do último parto%'
       or (select diagnostico_prenhez from coberturas where id = v_cob) <> 'pendente' then
      raise exception 'FALHOU [diagnóstico 0051]: cobertura de antes do parto não pode ser diagnosticada (veio %)', v_r;
    end if;

    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 91002, 'novilha') returning id into v_vaca_b;
    insert into coberturas (vaca_id, data_cobertura) values (v_vaca_b, _hoje_fazenda() - 360);
    v_r := bot_diagnosticar_prenhez('5500000000001', 91002, 'positivo');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%já teria sido%' then
      raise exception 'FALHOU [diagnóstico 0051]: positivo com parto previsto no passado deveria ser recusado (veio %)', v_r;
    end if;
    v_r := bot_diagnosticar_prenhez('5500000000001', 91002, 'negativo');
    if not (v_r->>'ok')::boolean or (select status_reprodutivo from vacas where id = v_vaca_b) <> 'vazia' then
      raise exception 'FALHOU [diagnóstico 0051]: negativo na cobertura atual deveria valer (veio %)', v_r;
    end if;
  end;

  -- datas do ciclo conferidas ao gravar (0052)
  declare
    v_vaca_c uuid;
    v_vaca_d uuid;
    v_vaca_e uuid;
    v_r jsonb;
  begin
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 91003, 'lactacao') returning id into v_vaca_c;
    insert into partos (vaca_id, data_parto) values (v_vaca_c, _hoje_fazenda() - 100);

    v_r := bot_registrar_cobertura('5500000000001', 91003, _hoje_fazenda() + 5, null);
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%no futuro%' then
      raise exception 'FALHOU [0052]: cobertura no futuro deveria ser recusada (veio %)', v_r;
    end if;
    v_r := bot_registrar_cobertura('5500000000001', 91003, _hoje_fazenda() - 200, null);
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%antes do último parto%' then
      raise exception 'FALHOU [0052]: cobertura antes do parto ativo deveria ser recusada (veio %)', v_r;
    end if;

    -- cobertura positiva antiga, solta, de antes do parto atual: o próximo parto não pode herdá-la
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 91004, 'lactacao') returning id into v_vaca_d;
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez) values (v_vaca_d, _hoje_fazenda() - 700, 'positivo');
    insert into partos (vaca_id, data_parto) values (v_vaca_d, _hoje_fazenda() - 400);
    v_r := bot_registrar_parto('5500000000001', 91004, _hoje_fazenda(), null, 'femea');
    if not (v_r->>'ok')::boolean or (select cobertura_id from partos where vaca_id = v_vaca_d and ativa) is not null then
      raise exception 'FALHOU [0052]: parto não deveria ligar cobertura de antes do parto anterior (veio %)', v_r;
    end if;

    -- positiva com intervalo curto demais: parto aceito, sem ligar, com aviso
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 91005, 'novilha') returning id into v_vaca_e;
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez) values (v_vaca_e, _hoje_fazenda() - 100, 'positivo');
    v_r := bot_registrar_parto('5500000000001', 91005, _hoje_fazenda() + 3, null, 'macho');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%no futuro%' then
      raise exception 'FALHOU [0052]: parto no futuro deveria ser recusado (veio %)', v_r;
    end if;
    v_r := bot_registrar_parto('5500000000001', 91005, _hoje_fazenda(), null, 'macho');
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%Atenção%'
       or (select cobertura_id from partos where vaca_id = v_vaca_e and ativa) is not null then
      raise exception 'FALHOU [0052]: gestação de 100 dias deveria registrar o parto sem ligar e avisar (veio %)', v_r;
    end if;
    v_r := bot_registrar_parto('5500000000001', 91005, _hoje_fazenda() - 10, null, 'macho');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%não é depois do último parto%' then
      raise exception 'FALHOU [0052]: parto antes do parto ativo deveria ser recusado (veio %)', v_r;
    end if;
  end;

  -- perfil da fazenda (0053): histórico por data, campos parciais, conferências e cadastro
  declare
    v_perfil perfis_fazenda;
    v_conta uuid;
    v_pat uuid;
  begin
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    v_perfil := salvar_perfil_fazenda(v_propriedade_id,
      '{"area_total_ha": "20,5", "area_leite_ha": "12", "irrigado": "true", "area_irrigada_ha": "3", "raca": "girolando"}');
    if v_perfil.area_total_ha <> 20.5 or v_perfil.area_irrigada_ha <> 3 or v_perfil.raca <> 'girolando'
       or v_perfil.data_referencia <> _hoje_fazenda() then
      raise exception 'FALHOU [perfil]: primeira gravação errada (veio %)', row_to_json(v_perfil);
    end if;

    -- mesmo dia: corrige a linha do dia e mantém o que não veio
    v_perfil := salvar_perfil_fazenda(v_propriedade_id, '{"pessoas": "2", "mao_de_obra": "familia"}');
    if (select count(*) from perfis_fazenda where propriedade_id = v_propriedade_id) <> 1
       or v_perfil.area_leite_ha <> 12 or v_perfil.pessoas <> 2 then
      raise exception 'FALHOU [perfil]: no mesmo dia deveria corrigir a linha, sem perder campos (veio %)', row_to_json(v_perfil);
    end if;

    -- outro dia: linha nova, e o atual é o mais recente
    update perfis_fazenda set data_referencia = _hoje_fazenda() - 40, registrado_em = now() - interval '40 days'
    where propriedade_id = v_propriedade_id;
    perform salvar_perfil_fazenda(v_propriedade_id, '{"raca": "jersey", "irrigado": "false"}');
    if (select count(*) from perfis_fazenda where propriedade_id = v_propriedade_id) <> 2
       or (select raca from perfil_fazenda_atual where propriedade_id = v_propriedade_id) <> 'jersey'
       or (select area_irrigada_ha from perfil_fazenda_atual where propriedade_id = v_propriedade_id) is not null
       or (select area_total_ha from perfil_fazenda_atual where propriedade_id = v_propriedade_id) <> 20.5 then
      raise exception 'FALHOU [perfil]: mudança em outro dia deveria virar linha nova com o histórico';
    end if;

    -- sem mudança: não cria linha
    perform salvar_perfil_fazenda(v_propriedade_id, '{"raca": "jersey"}');
    if (select count(*) from perfis_fazenda where propriedade_id = v_propriedade_id) <> 2 then
      raise exception 'FALHOU [perfil]: salvar sem mudança não deveria criar histórico';
    end if;

    begin
      perform salvar_perfil_fazenda(v_propriedade_id, '{"area_leite_ha": "30"}');
      raise exception 'FALHOU [perfil]: área do leite maior que a total deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%não pode ser maior que a área total%' then
        raise exception 'FALHOU [perfil]: erro inesperado: %', sqlerrm;
      end if;
    end;

    -- cadastro "Sou produtor" com as 3 perguntas
    insert into auth.users (id, email, raw_user_meta_data)
    values (gen_random_uuid(), '__produtor_perfil__@exemplo.invalid',
            '{"nome_propriedade": "__com_perfil__", "nome_produtor": "Y", "whatsapp": "(88) 97777-5555",
              "perfil": {"area_leite_ha": "8", "irrigado": "true", "area_irrigada_ha": "2", "raca": "gir"}}')
    returning id into v_conta;
    if (select raca from perfil_fazenda_atual pa join propriedades p on p.id = pa.propriedade_id
        where p.nome_propriedade = '__com_perfil__') is distinct from 'gir' then
      raise exception 'FALHOU [perfil no cadastro]: as perguntas do cadastro deveriam virar o perfil';
    end if;

    -- patrimônio: data e autor de quando foi salvo
    -- tipo do ativo só da lista (0060)
    begin
      insert into patrimonio (propriedade_id, tipo_ativo, valor_total) values (v_propriedade_id, 'Trator', 1000);
      raise exception 'FALHOU [patrimônio]: tipo fora da lista deveria ser recusado';
    exception when check_violation then
      null;
    end;
    insert into patrimonio (propriedade_id, tipo_ativo, valor_total) values (v_propriedade_id, 'maquinas', 1000)
    returning id into v_pat;
    update patrimonio set valor_total = 900 where id = v_pat;
    if (select criado_por from patrimonio where id = v_pat) is distinct from v_usuario_id
       or (select atualizado_em from patrimonio where id = v_pat) is null then
      raise exception 'FALHOU [patrimônio]: deveria gravar quem salvou e quando';
    end if;
  end;

  -- WhatsApp já cadastrado, conferido no cadastro antes de criar a conta (0054)
  if not whatsapp_ja_cadastrado('(55) 0000-00001') and not whatsapp_ja_cadastrado('5500000000001') then
    raise exception 'FALHOU [whatsapp_ja_cadastrado]: número de uma fazenda deveria dar sim';
  end if;
  if whatsapp_ja_cadastrado('(85) 91234-0000') or whatsapp_ja_cadastrado('123') or whatsapp_ja_cadastrado(null) then
    raise exception 'FALHOU [whatsapp_ja_cadastrado]: número livre, curto ou vazio deveria dar não';
  end if;

  -- doses do programa com o técnico (0055)
  declare
    v_tec uuid;
    v_touro uuid;
    v_vaca_t1 uuid;
    v_vaca_t2 uuid;
    v_vaca_t3 uuid;
    v_ent uuid;
    v_cob coberturas;
    v_transf entregas_doses;
    v_baixa baixas_doses_tecnico;
    v_r jsonb;
    v_saldo integer;
  begin
    insert into auth.users (id, email, raw_user_meta_data)
    values (gen_random_uuid(), '__tecnico_doses__@exemplo.invalid', '{"nome": "Técnico Doses", "perfil": "tecnico"}')
    returning id into v_tec;
    insert into usuarios_propriedades (usuario_id, propriedade_id, papel) values (v_tec, v_propriedade_id, 'tecnico');
    insert into touros (nome, codigo) values ('__touro_tecnico__', '__TT__') returning id into v_touro;
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo) values
      (v_propriedade_id, 92001, 'novilha') returning id into v_vaca_t1;
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo) values
      (v_propriedade_id, 92002, 'novilha') returning id into v_vaca_t2;
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo) values
      (v_propriedade_id, 92003, 'novilha') returning id into v_vaca_t3;

    insert into entregas_doses_tecnico (tecnico_id, touro_id, quantidade, data_entrega)
    values (v_tec, v_touro, 3, _hoje_fazenda()) returning id into v_ent;

    perform set_config('request.jwt.claim.sub', v_tec::text, true);

    begin
      perform registrar_cobertura(v_vaca_t1, _hoje_fazenda(), null, v_touro, true, true);
      raise exception 'FALHOU [0055]: dose de entrega não confirmada não deveria ser usada';
    exception when others then
      if sqlerrm not ilike '%confirme o recebimento%' then raise exception 'FALHOU [0055]: erro inesperado: %', sqlerrm; end if;
    end;

    perform confirmar_recebimento_doses_tecnico(v_ent);
    v_cob := registrar_cobertura(v_vaca_t1, _hoje_fazenda(), null, v_touro, true, true);
    if v_cob.dose_tecnico_id is distinct from v_tec then
      raise exception 'FALHOU [0055]: a cobertura deveria guardar que a dose era do técnico';
    end if;
    select saldo into v_saldo from saldo_doses_tecnico where tecnico_id = v_tec and touro_id = v_touro;
    if v_saldo <> 2 then
      raise exception 'FALHOU [0055]: saldo do técnico deveria ser 2 depois de usar 1 (veio %)', v_saldo;
    end if;
    if exists (select 1 from saldo_doses where propriedade_id = v_propriedade_id and touro_id = v_touro and utilizadas > 0) then
      raise exception 'FALHOU [0055]: dose do técnico não pode descontar do saldo da fazenda';
    end if;

    -- transferência pra fazenda: sai do técnico na hora, entra na fazenda quando ela confirma
    v_transf := transferir_doses_tecnico(v_propriedade_id, v_touro, 1, 'sobrou');
    select saldo into v_saldo from saldo_doses_tecnico where tecnico_id = v_tec and touro_id = v_touro;
    if v_saldo <> 1 or (select a_receber from saldo_doses where propriedade_id = v_propriedade_id and touro_id = v_touro) <> 1 then
      raise exception 'FALHOU [0055]: transferência deveria tirar do técnico e ficar a receber na fazenda';
    end if;
    begin
      perform confirmar_recebimento_doses(v_transf.id);
      raise exception 'FALHOU [0055]: o técnico não pode confirmar a própria transferência';
    exception when others then
      if sqlerrm not ilike '%quem recebe%' then raise exception 'FALHOU [0055]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    perform confirmar_recebimento_doses(v_transf.id);
    if (select saldo from saldo_doses where propriedade_id = v_propriedade_id and touro_id = v_touro) <> 1 then
      raise exception 'FALHOU [0055]: a fazenda deveria ter 1 dose depois de confirmar a transferência';
    end if;
    perform set_config('request.jwt.claim.sub', v_tec::text, true);

    -- perda zera o saldo; sem saldo, cobertura com dose do técnico é recusada; desfazer devolve
    v_baixa := registrar_baixa_doses_tecnico(v_touro, 1, 'perda', _hoje_fazenda(), 'palheta quebrou');
    begin
      perform registrar_cobertura(v_vaca_t2, _hoje_fazenda(), null, v_touro, true, true);
      raise exception 'FALHOU [0055]: sem saldo do técnico a cobertura deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%sem saldo de doses suas%' then raise exception 'FALHOU [0055]: erro inesperado: %', sqlerrm; end if;
    end;
    perform deletar_baixa_doses_tecnico(v_baixa.id);

    -- transferência cancelada devolve as doses ao técnico
    v_transf := transferir_doses_tecnico(v_propriedade_id, v_touro, 1);
    perform cancelar_transferencia_doses(v_transf.id);
    select saldo into v_saldo from saldo_doses_tecnico where tecnico_id = v_tec and touro_id = v_touro;
    if v_saldo <> 1 then
      raise exception 'FALHOU [0055]: cancelar a transferência deveria devolver a dose (veio %)', v_saldo;
    end if;

    -- Lançar no campo com a dose do técnico
    v_r := registrar_lancamento_campo(gen_random_uuid(), v_propriedade_id, 'cobertura',
      jsonb_build_object('vaca_id', v_vaca_t3, 'data', _hoje_fazenda(), 'touro_id', v_touro,
                         'dose_programa', true, 'dose_tecnico', true));
    if not (v_r->>'ok')::boolean or (select dose_tecnico_id from coberturas where vaca_id = v_vaca_t3) is distinct from v_tec then
      raise exception 'FALHOU [0055]: Lançar no campo deveria usar a dose do técnico (veio %)', v_r;
    end if;

    -- arquivar a cobertura (registrar_parto lista as colunas) não pode devolver a dose ao técnico
    insert into coberturas_historico (id, vaca_id, data_cobertura, diagnostico_prenhez, touro_semen, touro_id, dose_programa, created_at)
    select id, vaca_id, data_cobertura, diagnostico_prenhez, touro_semen, touro_id, dose_programa, created_at
    from coberturas where id = v_cob.id;
    delete from coberturas where id = v_cob.id;
    if (select dose_tecnico_id from coberturas_historico where id = v_cob.id) is distinct from v_tec
       or (select saldo from saldo_doses_tecnico where tecnico_id = v_tec and touro_id = v_touro) <> 0 then
      raise exception 'FALHOU [0055]: no histórico a dose continua sendo do técnico';
    end if;

    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- técnico cadastra fazendas de acompanhamento (0056)
  -- ============================================================

  declare
    v_tecn uuid := (select id from auth.users where email = '__tecnico_teste__@exemplo.invalid');
    v_faz uuid;
    v_res jsonb;
  begin
    insert into gestores (usuario_id) values (v_usuario_id) on conflict do nothing;
    delete from tecnicos_cadastradores;

    -- técnico sem autorização não cadastra
    perform set_config('request.jwt.claim.sub', v_tecn::text, true);
    begin
      perform tecnico_criar_fazenda('__faz_acomp__', 'Fulano');
      raise exception 'FALHOU [0056]: técnico sem autorização deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%não está autorizada%' then raise exception 'FALHOU [0056]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform adicionar_tecnico_cadastrador('__tecnico_teste__@exemplo.invalid');
      raise exception 'FALHOU [0056]: não gestor não autoriza ninguém';
    exception when others then
      if sqlerrm not ilike '%Só o gestor%' then raise exception 'FALHOU [0056]: erro inesperado: %', sqlerrm; end if;
    end;

    -- o gestor autoriza
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    perform adicionar_tecnico_cadastrador(' __Tecnico_Teste__@exemplo.invalid ');
    begin
      perform adicionar_tecnico_cadastrador('__tecnico_teste__@exemplo.invalid');
      raise exception 'FALHOU [0056]: autorizar duas vezes deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já pode cadastrar%' then raise exception 'FALHOU [0056]: erro inesperado: %', sqlerrm; end if;
    end;

    -- o técnico cadastra: sem WhatsApp, plano de acompanhamento, ligado a ele como técnico
    perform set_config('request.jwt.claim.sub', v_tecn::text, true);
    if not posso_cadastrar_fazendas() then raise exception 'FALHOU [0056]: posso_cadastrar_fazendas deveria ser true'; end if;
    v_faz := tecnico_criar_fazenda(' __faz_acomp__ ', 'Fulano', 'Quixadá', 'ce');
    if (select plano from propriedades where id = v_faz) <> 'acompanhamento'
       or (select estado from propriedades where id = v_faz) <> 'CE'
       or exists (select 1 from usuarios_whatsapp where propriedade_id = v_faz)
       or (select papel from usuarios_propriedades where propriedade_id = v_faz and usuario_id = v_tecn) is distinct from 'tecnico' then
      raise exception 'FALHOU [0056]: fazenda de acompanhamento não ficou como esperado';
    end if;
    begin
      perform tecnico_criar_fazenda('__FAZ_ACOMP__', 'Outro', 'quixadá');
      raise exception 'FALHOU [0056]: nome repetido no mesmo município deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%Já existe a fazenda%' then raise exception 'FALHOU [0056]: erro inesperado: %', sqlerrm; end if;
    end;

    -- lote: conferir não grava; importar grava só o que está certo; repetida na própria planilha cai
    v_res := tecnico_criar_fazendas('[
      {"linha":2,"nome_propriedade":"__lote_a__","nome_produtor":"Ana","municipio":"Tauá","estado":"CE"},
      {"linha":3,"nome_propriedade":"__lote_b__","nome_produtor":"Beto"},
      {"linha":4,"nome_propriedade":"__lote_a__","nome_produtor":"Ana","municipio":"Tauá"},
      {"linha":5,"nome_propriedade":"__lote_c__"},
      {"linha":6,"erro":"data inválida"}
    ]'::jsonb, false);
    if (v_res->>'ok')::int <> 2 or (v_res->>'erros')::int <> 3
       or exists (select 1 from propriedades where nome_propriedade like '\_\_lote\_%') then
      raise exception 'FALHOU [0056]: conferir o lote deveria contar 2 certas, 3 com erro e não gravar nada (veio %)', v_res;
    end if;
    v_res := tecnico_criar_fazendas('[
      {"linha":2,"nome_propriedade":"__lote_a__","nome_produtor":"Ana","municipio":"Tauá","estado":"CE"},
      {"linha":3,"nome_propriedade":"__lote_b__","nome_produtor":"Beto"},
      {"linha":4,"nome_propriedade":"__lote_a__","nome_produtor":"Ana","municipio":"Tauá"}
    ]'::jsonb, true);
    if (v_res->>'ok')::int <> 2 or (v_res->>'erros')::int <> 1
       or (select count(*) from propriedades where nome_propriedade like '\_\_lote\_%' and plano = 'acompanhamento') <> 2
       or (select count(*) from usuarios_propriedades up join propriedades p on p.id = up.propriedade_id
           where p.nome_propriedade like '\_\_lote\_%' and up.usuario_id = v_tecn and up.papel = 'tecnico') <> 2 then
      raise exception 'FALHOU [0056]: importar o lote deveria gravar 2 fazendas ligadas ao técnico (veio %)', v_res;
    end if;

    -- retirar a autorização não apaga o que já foi cadastrado
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    perform remover_tecnico_cadastrador(v_tecn);
    perform set_config('request.jwt.claim.sub', v_tecn::text, true);
    begin
      perform tecnico_criar_fazenda('__faz_acomp2__', 'Fulano');
      raise exception 'FALHOU [0056]: sem a autorização não cadastra mais';
    exception when others then
      if sqlerrm not ilike '%não está autorizada%' then raise exception 'FALHOU [0056]: erro inesperado: %', sqlerrm; end if;
    end;
    if not exists (select 1 from propriedades where id = v_faz) then
      raise exception 'FALHOU [0056]: a fazenda cadastrada deveria continuar';
    end if;

    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- botijão de nitrogênio (0058)
  -- ============================================================

  declare
    v_ab botijao_abastecimentos;
    v_foto text;
    v_fin_antes integer;
  begin
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    v_fin_antes := (select count(*) from financeiro where propriedade_id = v_propriedade_id);

    -- registra: grava o abastecimento E a despesa ligada, com autoria
    v_ab := registrar_abastecimento_botijao(v_propriedade_id, current_date, 42.5, 180, v_propriedade_id::text || '/teste.jpg');
    if v_ab.nivel_cm <> 42.5 or v_ab.valor <> 180 or v_ab.financeiro_id is null or v_ab.criado_por is distinct from v_usuario_id then
      raise exception 'FALHOU [0058]: abastecimento não ficou como esperado (%)', v_ab;
    end if;
    if not exists (
      select 1 from financeiro f
      where f.id = v_ab.financeiro_id and f.tipo = 'despesa' and f.valor = 180
        and f.categoria = 'inseminacao artificial' and f.data = current_date and f.propriedade_id = v_propriedade_id
    ) then
      raise exception 'FALHOU [0058]: a despesa do abastecimento deveria ter ido pro Financeiro';
    end if;

    -- validações
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date, 40, 100, null);
      raise exception 'FALHOU [0058]: sem foto deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%foto%obrigat%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date, 40, 100, gen_random_uuid()::text || '/outra.jpg');
      raise exception 'FALHOU [0058]: foto na pasta de outra fazenda deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%foto%obrigat%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date + 3, 40, 100, v_propriedade_id::text || '/a.jpg');
      raise exception 'FALHOU [0058]: data futura deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%futuro%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date, 250, 100, v_propriedade_id::text || '/a.jpg');
      raise exception 'FALHOU [0058]: nível acima de 200 cm deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%entre 0 e 200%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date, 40, 0, v_propriedade_id::text || '/a.jpg');
      raise exception 'FALHOU [0058]: valor zero deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%valor%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    -- nenhuma recusa deixou despesa pra trás
    if (select count(*) from financeiro where propriedade_id = v_propriedade_id) <> v_fin_antes + 1 then
      raise exception 'FALHOU [0058]: só o abastecimento válido deveria ter gerado despesa';
    end if;

    -- quem não tem vínculo com a fazenda não registra nem apaga
    perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    begin
      perform registrar_abastecimento_botijao(v_propriedade_id, current_date, 40, 100, v_propriedade_id::text || '/a.jpg');
      raise exception 'FALHOU [0058]: sem vínculo não registra';
    exception when others then
      if sqlerrm not ilike '%sem acesso%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform excluir_abastecimento_botijao(v_ab.id);
      raise exception 'FALHOU [0058]: sem vínculo não apaga';
    exception when others then
      if sqlerrm not ilike '%sem acesso%' then raise exception 'FALHOU [0058]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    -- WhatsApp: o bot usa a mesma regra
    -- (o telefone 5500000000001 é da fazenda de teste; número solto como "42,5" também vale)
    if _numero_do_texto('1.234,50') <> 1234.5 or _numero_do_texto('42,5') <> 42.5 or _numero_do_texto('180') <> 180
       or _numero_do_texto('abc') is not null then
      raise exception 'FALHOU [0058]: _numero_do_texto não leu os formatos esperados';
    end if;
    perform set_config('request.jwt.claim.sub', '', true);
    v_bot := bot_registrar_botijao('5500000000001', jsonb_build_object('nivel_cm', 38, 'valor', '150,5', 'foto_path', v_propriedade_id::text || '/bot.jpg'));
    if not (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%38%R$ 150,50%'
       or not exists (select 1 from botijao_abastecimentos where foto_path = v_propriedade_id::text || '/bot.jpg' and criado_via = 'whatsapp' and data = _hoje_fazenda() and valor = 150.5)
       or not exists (select 1 from financeiro where propriedade_id = v_propriedade_id and categoria = 'inseminacao artificial' and valor = 150.5) then
      raise exception 'FALHOU [0058]: o bot deveria registrar abastecimento e despesa (veio %)', v_bot;
    end if;
    -- a mesma foto não vale duas vezes
    v_bot := bot_registrar_botijao('5500000000001', jsonb_build_object('nivel_cm', 38, 'valor', 150, 'foto_path', v_propriedade_id::text || '/bot.jpg'));
    if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%já foi usada%' then
      raise exception 'FALHOU [0058]: foto repetida deveria ser recusada (veio %)', v_bot;
    end if;
    -- faltando dado, o bot pergunta (e não grava nada)
    v_bot := bot_registrar_botijao('5500000000001', jsonb_build_object('nivel_cm', 38, 'valor', 150));
    if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%foto%' then
      raise exception 'FALHOU [0058]: sem foto o bot deveria pedir a foto (veio %)', v_bot;
    end if;
    v_bot := bot_registrar_botijao('5500000000001', jsonb_build_object('valor', 150, 'foto_path', v_propriedade_id::text || '/x.jpg'));
    if (v_bot->>'ok')::boolean or v_bot->>'mensagem' not ilike '%nível%' then
      raise exception 'FALHOU [0058]: sem nível o bot deveria perguntar (veio %)', v_bot;
    end if;
    v_bot := bot_registrar_botijao('5500000000001', jsonb_build_object('nivel_cm', 38, 'valor', 150, 'foto_path', gen_random_uuid()::text || '/outra.jpg'));
    if (v_bot->>'ok')::boolean then
      raise exception 'FALHOU [0058]: foto de outra fazenda deveria ser recusada';
    end if;
    v_bot := bot_registrar_botijao('5599999999999', jsonb_build_object('nivel_cm', 38, 'valor', 150, 'foto_path', v_propriedade_id::text || '/y.jpg'));
    if (v_bot->>'ok')::boolean then
      raise exception 'FALHOU [0058]: número não cadastrado deveria ser recusado';
    end if;
    -- pela ação genérica do bot
    v_bot := bot_acao('5500000000001', 'registrar_botijao', jsonb_build_object('nivel_cm', 40, 'valor', 90, 'data', '2020-01-02', 'foto_path', v_propriedade_id::text || '/acao.jpg'));
    if not (v_bot->>'ok')::boolean or not exists (select 1 from botijao_abastecimentos where foto_path = v_propriedade_id::text || '/acao.jpg' and data = date '2020-01-02') then
      raise exception 'FALHOU [0058]: bot_acao registrar_botijao deveria gravar com a data falada (veio %)', v_bot;
    end if;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    -- apagar devolve o caminho da foto e leva a despesa junto
    v_foto := excluir_abastecimento_botijao(v_ab.id);
    if v_foto <> v_propriedade_id::text || '/teste.jpg'
       or exists (select 1 from botijao_abastecimentos where id = v_ab.id)
       or exists (select 1 from financeiro where id = v_ab.financeiro_id) then
      raise exception 'FALHOU [0058]: excluir deveria apagar abastecimento e despesa e devolver o caminho da foto';
    end if;
  end;

  -- ============================================================
  -- limite diário do bot (0059)
  -- ============================================================

  declare
    v_r jsonb;
    v_uso record;
  begin
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    insert into gestores (usuario_id) values (v_usuario_id) on conflict do nothing;

    -- padrão 30, sem limite próprio
    select * into v_uso from gestor_uso_bot() where propriedade_id = v_propriedade_id;
    if v_uso.limite <> 30 or v_uso.limite_proprio is not null or v_uso.usadas_hoje <> 0 then
      raise exception 'FALHOU [0059]: fazenda nova deveria estar no padrão de 30, sem uso (veio %)', v_uso;
    end if;

    perform gestor_definir_limite_bot(v_propriedade_id, 2);
    begin
      perform gestor_definir_limite_bot(v_propriedade_id, 0);
      raise exception 'FALHOU [0059]: limite zero deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%entre 1 e 1000%' then raise exception 'FALHOU [0059]: erro inesperado: %', sqlerrm; end if;
    end;

    -- o bot (service role, sem usuário) consome a cota da fazenda, por qualquer número dela
    perform set_config('request.jwt.claim.sub', '', true);
    v_r := bot_consumir_interacao('5500000000001@s.whatsapp.net');
    if not (v_r->>'ok')::boolean or (v_r->>'usadas')::int <> 1 then
      raise exception 'FALHOU [0059]: primeira interação deveria passar (veio %)', v_r;
    end if;
    v_r := bot_consumir_interacao('5500000000001');
    if not (v_r->>'ok')::boolean or (v_r->>'usadas')::int <> 2 then
      raise exception 'FALHOU [0059]: segunda interação deveria passar (veio %)', v_r;
    end if;
    -- estourou: recusa e avisa uma vez só
    v_r := bot_consumir_interacao('5500000000001');
    if (v_r->>'ok')::boolean or not (v_r->>'avisar')::boolean or v_r->>'mensagem' not ilike '%2 mensagens de hoje%' then
      raise exception 'FALHOU [0059]: acima do limite deveria recusar e avisar (veio %)', v_r;
    end if;
    v_r := bot_consumir_interacao('5500000000001');
    if (v_r->>'ok')::boolean or (v_r->>'avisar')::boolean then
      raise exception 'FALHOU [0059]: o aviso de limite deveria sair uma vez só no dia (veio %)', v_r;
    end if;
    if (select interacoes from bot_uso_diario where propriedade_id = v_propriedade_id and dia = _hoje_fazenda()) <> 2 then
      raise exception 'FALHOU [0059]: recusa não deveria contar como interação';
    end if;
    -- número sem fazenda não é barrado aqui (quem barra é o "Acesso Liberado?")
    v_r := bot_consumir_interacao('5599999999999');
    if not (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0059]: número sem fazenda não deveria ser contado (veio %)', v_r;
    end if;

    -- voltando ao padrão, libera de novo no mesmo dia
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    perform gestor_definir_limite_bot(v_propriedade_id, null);
    select * into v_uso from gestor_uso_bot() where propriedade_id = v_propriedade_id;
    if v_uso.limite <> 30 or v_uso.limite_proprio is not null or v_uso.usadas_hoje <> 2 then
      raise exception 'FALHOU [0059]: gestor_uso_bot deveria mostrar o padrão e 2 usadas (veio %)', v_uso;
    end if;
    perform set_config('request.jwt.claim.sub', '', true);
    v_r := bot_consumir_interacao('5500000000001');
    if not (v_r->>'ok')::boolean or (v_r->>'usadas')::int <> 3 then
      raise exception 'FALHOU [0059]: com o limite padrão deveria liberar de novo (veio %)', v_r;
    end if;

    -- só o gestor vê e muda
    perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    begin
      perform gestor_definir_limite_bot(v_propriedade_id, 50);
      raise exception 'FALHOU [0059]: quem não é gestor não muda o limite';
    exception when others then
      if sqlerrm not ilike '%apenas o gestor%' then raise exception 'FALHOU [0059]: erro inesperado: %', sqlerrm; end if;
    end;
    begin
      perform * from gestor_uso_bot();
      raise exception 'FALHOU [0059]: quem não é gestor não vê o uso';
    exception when others then
      if sqlerrm not ilike '%apenas o gestor%' then raise exception 'FALHOU [0059]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- WhatsApp: vaca pelo nome (0061)
  -- ============================================================

  declare
    v_r jsonb;
  begin
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo, status_reprodutivo) values
      (v_propriedade_id, 93001, 'Mimosa Bot', 'lactacao', 'vazia'),
      (v_propriedade_id, 93002, 'Gêmea Bot', 'novilha', 'vazia'),
      (v_propriedade_id, 93003, 'gemea bot', 'novilha', 'vazia');
    perform set_config('request.jwt.claim.sub', '', true);

    -- acha pelo nome sem acento/maiúscula/espaço extra
    v_r := bot_resolver_vacas('5500000000001', '{"nome_vaca": "  mimosa   BOT "}');
    if not (v_r->>'ok')::boolean or v_r->'entidades'->>'numero_vaca' <> '93001' then
      raise exception 'FALHOU [0061]: deveria achar a Mimosa pelo nome (veio %)', v_r;
    end if;
    -- mãe pelo nome
    v_r := bot_resolver_vacas('5500000000001', '{"numero_vaca": "93010", "nome_mae": "Mimosa Bot"}');
    if not (v_r->>'ok')::boolean or v_r->'entidades'->>'numero_mae' <> '93001' or v_r->'entidades'->>'numero_vaca' <> '93010' then
      raise exception 'FALHOU [0061]: deveria achar a mãe pelo nome e manter o número da filha (veio %)', v_r;
    end if;
    -- número falado vale mais que o nome
    v_r := bot_resolver_vacas('5500000000001', '{"numero_vaca": "7", "nome_vaca": "Mimosa Bot"}');
    if v_r->'entidades'->>'numero_vaca' <> '7' then
      raise exception 'FALHOU [0061]: com número falado, o nome não troca (veio %)', v_r;
    end if;
    -- não acha: pergunta, sem gravar nada
    v_r := bot_resolver_vacas('5500000000001', '{"nome_vaca": "Fantasma"}');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%Não achei vaca chamada "Fantasma"%' then
      raise exception 'FALHOU [0061]: nome inexistente deveria perguntar o número (veio %)', v_r;
    end if;
    -- nome de duas vacas: pergunta qual
    v_r := bot_resolver_vacas('5500000000001', '{"nome_vaca": "gêmea bot"}');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%mais de uma vaca%93002, 93003%' then
      raise exception 'FALHOU [0061]: nome ambíguo deveria listar os números (veio %)', v_r;
    end if;
    -- vaca de outra fazenda não aparece; número não cadastrado é recusado
    v_r := bot_resolver_vacas('5599999999999', '{"nome_vaca": "Mimosa Bot"}');
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0061]: telefone sem fazenda não resolve (veio %)', v_r;
    end if;
    -- sem nome: devolve as entidades como vieram
    v_r := bot_resolver_vacas('5500000000001', '{"numero_vaca": "12", "litros": 15}');
    if not (v_r->>'ok')::boolean or v_r->'entidades' <> '{"numero_vaca": "12", "litros": 15}'::jsonb then
      raise exception 'FALHOU [0061]: sem nome não deveria mudar nada (veio %)', v_r;
    end if;

    -- a resposta da consulta mostra o nome junto do número (0062)
    v_r := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "93001", "tipo_relatorio": "geral"}', '', false);
    if v_r->>'mensagem' not ilike '%Vaca 93001 · Mimosa Bot* — reprodução%'
       or v_r->>'mensagem' not ilike '%vaca 93001 · Mimosa Bot%' then
      raise exception 'FALHOU [0062]: a resposta deveria mostrar o nome da vaca (veio %)', v_r;
    end if;
    -- vaca sem nome continua só com o número
    v_r := bot_consultar('5500000000001', 'consultar_vaca', '{"numero_vaca": "90002", "tipo_relatorio": "reprodutivo"}', '', false);
    if v_r->>'mensagem' not ilike '%Vaca 90002* — reprodução%' then
      raise exception 'FALHOU [0062]: vaca sem nome deveria ficar só com o número (veio %)', v_r;
    end if;

    -- as respostas de registro também mostram o nome (0066)
    v_r := bot_registrar_parto('5500000000001', 93001, _hoje_fazenda() - 10, null, null);
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%vaca 93001 · Mimosa Bot%' then
      raise exception 'FALHOU [0066]: resposta do parto deveria ter o nome (veio %)', v_r;
    end if;
    v_r := bot_registrar_leite('5500000000001', 93001, 10, _hoje_fazenda(), 'manha');
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%10 L da vaca 93001 · Mimosa Bot %' then
      raise exception 'FALHOU [0066]: resposta do leite deveria ter o nome (veio %)', v_r;
    end if;
    v_r := bot_localizar_leite_exclusao('5500000000001', 93001, _hoje_fazenda(), 'manha');
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%vaca 93001 · Mimosa Bot,%'
       or v_r->>'descricao' not ilike 'vaca 93001 · Mimosa Bot,%' then
      raise exception 'FALHOU [0066]: pergunta da exclusão deveria ter o nome (veio %)', v_r;
    end if;
    v_r := bot_excluir_leite('5500000000001', (v_r->>'registro_id')::uuid);
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%vaca 93001 · Mimosa Bot,%' then
      raise exception 'FALHOU [0066]: resposta da exclusão deveria ter o nome (veio %)', v_r;
    end if;
    -- só o número inteiro, nunca duas vezes, e vaca sem nome fica como está
    if _bot_nome_das_vacas(v_propriedade_id, 'Vaca 930010, vaca 93001 · Mimosa Bot e vaca 90002.')
       <> 'Vaca 930010, vaca 93001 · Mimosa Bot e vaca 90002.' then
      raise exception 'FALHOU [0066]: troca do nome pegou o que não devia (veio %)',
        _bot_nome_das_vacas(v_propriedade_id, 'Vaca 930010, vaca 93001 · Mimosa Bot e vaca 90002.');
    end if;
    -- telefone de outra fazenda: não acrescenta nome nenhum
    v_r := _bot_resposta_com_nome('5599999999999', '{"mensagem": "vaca 93001"}');
    if v_r->>'mensagem' <> 'vaca 93001' then
      raise exception 'FALHOU [0066]: telefone sem fazenda não deveria ver o nome (veio %)', v_r;
    end if;

    -- leite de várias vacas na mesma mensagem (0067)
    v_r := bot_registrar_parto('5500000000001', 93002, _hoje_fazenda() - 10, null, null);
    if not (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0067]: preparo — parto da 93002 (veio %)', v_r;
    end if;
    v_r := bot_registrar_leites('5500000000001',
      '[{"nome_vaca": "mimosa bot", "litros": 10},
        {"numero_vaca": "93002", "litros": "8,5"},
        {"numero_vaca": "99999", "litros": 5},
        {"nome_vaca": "gemea bot", "litros": 3},
        {"numero_vaca": "93001", "litros": "muito"},
        {"numero_vaca": "93001", "litros": 4, "periodo": "manha"}]', _hoje_fazenda(), 'tarde');
    if not (v_r->>'ok')::boolean or (v_r->>'registrados')::int <> 3 or (v_r->>'recusados')::int <> 3
       or v_r->>'mensagem' not ilike 'Registrei 3 de 6 lançamentos de leite em % (tarde):%'
       or v_r->>'mensagem' not ilike '%• vaca 93001 · Mimosa Bot — 10 L' || chr(10) || '%'
       or v_r->>'mensagem' not ilike '%• vaca 93002 · Gêmea Bot — 8,5 L%'
       or v_r->>'mensagem' not ilike '%• vaca 93001 · Mimosa Bot — 4 L (manhã)%'
       or v_r->>'mensagem' not ilike '%Total: 22,5 L.%'
       or v_r->>'mensagem' not ilike '%vaca 99999: não está no cadastro%'
       or v_r->>'mensagem' not ilike '%"gemea bot": tem mais de uma vaca com esse nome (números 93002, 93003)%'
       or v_r->>'mensagem' not ilike '%vaca 93001 · Mimosa Bot: não entendi quantos litros%' then
      raise exception 'FALHOU [0067]: várias vacas — grava as certas e lista as erradas (veio %)', v_r;
    end if;
    if (select count(*) from controle_leite c join vacas v on v.id = c.vaca_id
        where v.propriedade_id = v_propriedade_id and v.numero_identificacao in (93001, 93002)
          and c.data_controle = _hoje_fazenda()) <> 3 then
      raise exception 'FALHOU [0067]: deveriam ficar 3 lançamentos gravados';
    end if;
    -- mandou de novo: mesma ordenha é recusada, nada duplica
    v_r := bot_registrar_leites('5500000000001',
      '[{"numero_vaca": "93001", "litros": 10}, {"numero_vaca": "93002", "litros": 8}]', _hoje_fazenda(), 'tarde');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike 'Não registrei nenhum lançamento de leite:%' then
      raise exception 'FALHOU [0067]: reenvio da mesma ordenha deveria ser recusado (veio %)', v_r;
    end if;
    -- lista vazia e lista grande demais
    v_r := bot_registrar_leites('5500000000001', '[]', null, null);
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0067]: lista vazia deveria ser recusada (veio %)', v_r;
    end if;
    v_r := bot_registrar_leites('5500000000001',
      (select jsonb_agg(jsonb_build_object('numero_vaca', g::text, 'litros', 5)) from generate_series(1, 41) g), null, null);
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%no máximo 40%' then
      raise exception 'FALHOU [0067]: mais de 40 vacas deveria pedir pra dividir (veio %)', v_r;
    end if;
    -- telefone sem fazenda
    v_r := bot_registrar_leites('5599999999999', '[{"numero_vaca": "93001", "litros": 10}]', null, null);
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0067]: telefone sem fazenda não grava (veio %)', v_r;
    end if;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- técnico libera o acesso do produtor (0063)
  -- ============================================================

  declare
    v_faz uuid;
    v_tec uuid := (select id from auth.users where email = '__tecnico_teste__@exemplo.invalid');
    v_prod uuid;
  begin
    insert into propriedades (nome_propriedade, nome_produtor) values ('__faz_0063__', 'x') returning id into v_faz;
    insert into usuarios_propriedades (usuario_id, propriedade_id, papel) values (v_tec, v_faz, 'tecnico');
    insert into auth.users (id, email) values (gen_random_uuid(), '__produtor_0063__@exemplo.invalid')
    returning id into v_prod;

    perform set_config('request.jwt.claim.sub', v_tec::text, true);
    if not pode_liberar_produtor(v_faz) then
      raise exception 'FALHOU [0063]: técnico da fazenda deveria poder liberar produtor';
    end if;
    perform vincular_produtor(v_faz, ' __PRODUTOR_0063__@exemplo.invalid');
    if (select papel from usuarios_propriedades where usuario_id = v_prod and propriedade_id = v_faz) is distinct from 'produtor' then
      raise exception 'FALHOU [0063]: técnico deveria ligar a conta como produtor';
    end if;
    -- técnico continua sem dar acesso de técnico
    begin
      perform vincular_tecnico(v_faz, '__produtor_0063__@exemplo.invalid');
      raise exception 'FALHOU [0063]: técnico não deveria dar acesso de técnico';
    exception when others then
      if sqlerrm not ilike '%Só o produtor%' then raise exception 'FALHOU [0063]: erro inesperado: %', sqlerrm; end if;
    end;
    -- fazenda em que o técnico não tem vínculo: recusado
    delete from usuarios_propriedades where usuario_id = v_tec and propriedade_id = v_faz;
    if pode_liberar_produtor(v_faz) then
      raise exception 'FALHOU [0063]: sem vínculo não deveria poder liberar';
    end if;
    begin
      perform vincular_produtor(v_faz, '__tecnico_teste__@exemplo.invalid');
      raise exception 'FALHOU [0063]: sem vínculo deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%Só o produtor, o técnico%' then raise exception 'FALHOU [0063]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
  end;

  -- ============================================================
  -- acompanhamento do programa: inseminações por mês, botijão e alerta de 60 dias (0064)
  -- ============================================================

  declare
    v_faz uuid;
    v_s botijao_situacao;
  begin
    -- a soma dos meses bate com as inseminações da aba Programa
    if (select coalesce(sum(inseminacoes), 0) from programa_inseminacoes_mes)
       <> (select coalesce(sum(doses_usadas), 0) from indicadores_reprodutivos_programa)
       or exists (select 1 from programa_inseminacoes_mes where prenhezes + negativos + pendentes <> inseminacoes) then
      raise exception 'FALHOU [0064]: inseminações por mês não batem com indicadores_reprodutivos_programa';
    end if;

    insert into propriedades (nome_propriedade, nome_produtor) values ('__faz_0064__', 'x') returning id into v_faz;
    insert into botijao_abastecimentos (propriedade_id, data, nivel_cm, valor, foto_path) values
      (v_faz, _hoje_fazenda() - 400, 10, 100, 'x/1.jpg'),
      (v_faz, _hoje_fazenda() - 70, 30, 180, 'x/2.jpg');
    select * into v_s from botijao_situacao where propriedade_id = v_faz;
    if v_s.dias_desde <> 70 or v_s.ultimo_nivel_cm <> 30 or v_s.abastecimentos_12m <> 1 or v_s.gasto_12m <> 180 then
      raise exception 'FALHOU [0064]: botijao_situacao errado (veio %)', v_s;
    end if;
    if not exists (select 1 from alertas_reprodutivos() where propriedade_id = v_faz and tipo = 'botijao_sem_abastecer' and dias = 70) then
      raise exception 'FALHOU [0064]: botijão há 70 dias sem abastecer deveria alertar';
    end if;
    insert into botijao_abastecimentos (propriedade_id, data, nivel_cm, valor, foto_path)
    values (v_faz, _hoje_fazenda() - 60, 40, 150, 'x/3.jpg');
    if exists (select 1 from alertas_reprodutivos() where propriedade_id = v_faz and tipo = 'botijao_sem_abastecer') then
      raise exception 'FALHOU [0064]: com 60 dias ainda não deveria alertar';
    end if;
  end;

  -- ============================================================
  -- autoria de conta excluída (0065)
  -- ============================================================

  declare
    v_conta uuid;
    v_vaca uuid;
    v_quando timestamptz;
  begin
    insert into auth.users (id, email) values (gen_random_uuid(), '__conta_que_sai__@exemplo.invalid') returning id into v_conta;
    insert into usuarios_propriedades (usuario_id, propriedade_id, papel) values (v_conta, v_propriedade_id, 'tecnico');
    perform set_config('request.jwt.claim.sub', v_conta::text, true);
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo) values (v_propriedade_id, 94001, 'novilha')
      returning id into v_vaca;
    update vacas set nome = 'Saideira' where id = v_vaca;   -- atualizado_por = a mesma conta
    select atualizado_em into v_quando from vacas where id = v_vaca;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    delete from auth.users where id = v_conta;
    if (select criado_por from vacas where id = v_vaca) is not null
       or (select atualizado_por from vacas where id = v_vaca) is not null then
      raise exception 'FALHOU [0065]: conta excluída deveria sair do criado_por/atualizado_por';
    end if;
    if (select atualizado_em from vacas where id = v_vaca) is distinct from v_quando
       or (select criado_via from vacas where id = v_vaca) <> 'site' then
      raise exception 'FALHOU [0065]: excluir a conta não deveria marcar a vaca como alterada';
    end if;

    -- duas alterações seguidas na mesma linha (o que travava a limpeza das fazendas de teste)
    update vacas set nome = 'Saideira 2' where id = v_vaca;
    update vacas set status_produtivo = 'lactacao' where id = v_vaca;
    if (select atualizado_por from vacas where id = v_vaca) is distinct from v_usuario_id then
      raise exception 'FALHOU [0065]: alteração normal deveria continuar gravando quem alterou';
    end if;
  end;

  -- ============================================================
  -- WhatsApp: cadastro pelo nome, filha com o número da bezerra (0070)
  -- ============================================================

  declare
    v_r jsonb;
    v_mae uuid;
    v_mae2 uuid;
  begin
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo, status_reprodutivo)
    values (v_propriedade_id, 95001, 'Graúna Bot', 'lactacao', 'vazia') returning id into v_mae;
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo, status_reprodutivo)
    values (v_propriedade_id, 95002, 'Calçada Bot', 'lactacao', 'vazia') returning id into v_mae2;
    insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo, data_nascimento) values
      (v_propriedade_id, v_mae, 95011, 'femea', _hoje_fazenda() - 600),
      (v_propriedade_id, v_mae, 95012, 'macho', _hoje_fazenda() - 200),
      (v_propriedade_id, v_mae2, 95021, 'femea', _hoje_fazenda() - 500),
      (v_propriedade_id, v_mae2, 95022, 'femea', _hoje_fazenda() - 100);

    -- no cadastro, o nome da vaca nova não é procurado; a mãe pelo nome continua
    v_r := bot_resolver_vacas('5500000000001', '{"nome_vaca": "Malu Bot", "nome_mae": "grauna bot"}', 'cadastrar_vaca');
    if not (v_r->>'ok')::boolean or v_r->'entidades'->>'numero_mae' <> '95001'
       or v_r->'entidades'->>'nome_vaca' <> 'Malu Bot' or v_r->'entidades' ? 'numero_vaca' then
      raise exception 'FALHOU [0070]: cadastro pelo nome deveria resolver só a mãe (veio %)', v_r;
    end if;
    -- fora do cadastro, nome que não existe continua perguntando
    v_r := bot_resolver_vacas('5500000000001', '{"nome_vaca": "Malu Bot"}', 'consultar_vaca');
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0070]: consulta de nome inexistente deveria perguntar (veio %)', v_r;
    end if;

    -- filha sem número: fica com o número da bezerra (a fêmea; o macho não conta) e com o nome
    v_r := bot_cadastrar_vaca('5500000000001', null, 95001, 'nascida', 'novilha', null, '  Malu   Bot ');
    if not (v_r->>'ok')::boolean or (v_r->>'numero')::integer <> 95011
       or v_r->>'mensagem' not ilike 'Vaca 95011 · Malu Bot (mesmo número da bezerra) cadastrada%vaca 95001 · Graúna Bot, vinculada ao registro de nascimento%' then
      raise exception 'FALHOU [0070]: Malu deveria virar a vaca 95011 com nome e mãe (veio %)', v_r;
    end if;
    if (select nome from vacas where propriedade_id = v_propriedade_id and numero_identificacao = 95011) <> 'Malu Bot'
       or (select vaca_id_gerada from bezerros where numero_identificacao = 95011 and mae_id = v_mae) is null
       or (select vaca_id_gerada from bezerros where numero_identificacao = 95012 and mae_id = v_mae) is not null then
      raise exception 'FALHOU [0070]: vaca 95011 deveria ter o nome e estar ligada só à bezerra 95011';
    end if;

    -- mesmo nome de novo: recusa, sem cadastrar outra
    v_r := bot_cadastrar_vaca('5500000000001', null, 95001, 'nascida', 'novilha', null, 'malu bot');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%Já tem a vaca 95011%' then
      raise exception 'FALHOU [0070]: nome repetido deveria ser recusado (veio %)', v_r;
    end if;

    -- mãe com duas bezerras sem cadastro: pergunta qual, não adivinha
    v_r := bot_cadastrar_vaca('5500000000001', null, 95002, 'nascida', 'novilha', null, 'Florzinha Bot');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%95021, 95022%'
       or exists (select 1 from vacas where propriedade_id = v_propriedade_id and nome = 'Florzinha Bot') then
      raise exception 'FALHOU [0070]: duas bezerras deveriam virar pergunta (veio %)', v_r;
    end if;
    -- com o número falado, cadastra
    v_r := bot_cadastrar_vaca('5500000000001', 95022, 95002, 'nascida', 'novilha', null, 'Florzinha Bot');
    if not (v_r->>'ok')::boolean
       or (select vaca_id_gerada from bezerros where numero_identificacao = 95022 and mae_id = v_mae2) is null then
      raise exception 'FALHOU [0070]: com o número, Florzinha deveria ser cadastrada e ligada (veio %)', v_r;
    end if;

    -- sem nome (n8n antigo, 6 parâmetros) continua funcionando
    v_r := bot_cadastrar_vaca('5500000000001', null, null, null, null, null);
    if not (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0070]: cadastro sem nome deveria continuar funcionando (veio %)', v_r;
    end if;
  end;

  -- ============================================================
  -- bezerro com nome, que passa pra vaca quando ela vira vaca (0071)
  -- ============================================================

  declare
    v_mae uuid;
    v_b1 uuid;
    v_b2 uuid;
    v_vaca vacas;
  begin
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo, status_reprodutivo)
    values (v_propriedade_id, 96001, 'Mãe 0071', 'lactacao', 'vazia') returning id into v_mae;
    insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo) values
      (v_propriedade_id, v_mae, 96011, 'femea') returning id into v_b1;
    insert into bezerros (propriedade_id, mae_id, numero_identificacao, sexo) values
      (v_propriedade_id, v_mae, 96012, 'femea') returning id into v_b2;

    perform definir_nome_bezerro(v_b1, '  Florzinha   Bot ');
    if (select nome from bezerros where id = v_b1) <> 'Florzinha Bot' then
      raise exception 'FALHOU [0071]: nome do bezerro deveria ser gravado limpo';
    end if;
    perform definir_nome_bezerro(v_b2, 'Mimosa Bot');   -- nome que já é de uma vaca (0061)

    -- sem vínculo com a fazenda: recusa
    perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    begin
      perform definir_nome_bezerro(v_b1, 'Intrusa');
      raise exception 'FALHOU [0071]: quem não é da fazenda não muda o nome';
    exception when others then
      if sqlerrm not ilike '%sem acesso%' then raise exception 'FALHOU [0071]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    -- virou vaca: leva o nome
    v_vaca := promover_bezerro(v_b1);
    if (select nome from vacas where id = v_vaca.id) <> 'Florzinha Bot' then
      raise exception 'FALHOU [0071]: a vaca deveria herdar o nome da bezerra';
    end if;
    -- nome já usado por outra vaca: a vaca nova fica sem nome (não duplica)
    v_vaca := promover_bezerro(v_b2);
    if (select nome from vacas where id = v_vaca.id) is not null then
      raise exception 'FALHOU [0071]: nome repetido não deveria passar pra vaca';
    end if;
  end;

  -- ============================================================
  -- kit com quem recebe: confirmação única, abastecimento do kit e alerta de 60 dias (0074)
  -- ============================================================

  declare
    v_kit1 uuid := (select id from kits_inseminacao where patrimonio = '__999.001-1');  -- fazenda, 2 doses pendentes (0069)
    v_kit3 uuid;
    v_kit4 uuid;
    v_tec uuid;
    v_faz uuid;
    v_ab botijao_abastecimentos;
    v_n integer;
  begin
    -- a fazenda vê o kit com as doses que vieram nele
    if not exists (select 1 from kits_comigo(v_propriedade_id) k
                   where k.id = v_kit1 and jsonb_array_length(k.doses) = 1 and not (k.doses->0->>'recebido')::boolean) then
      raise exception 'FALHOU [0074]: a fazenda deveria ver o kit com as doses pendentes';
    end if;

    -- quem não é da fazenda não confirma
    perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    begin
      perform confirmar_recebimento_kit(v_kit1);
      raise exception 'FALHOU [0074]: quem não está com o kit não confirma';
    exception when others then
      if sqlerrm not ilike '%não está com você%' then raise exception 'FALHOU [0074]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    -- uma confirmação: o kit e as doses dele
    v_n := confirmar_recebimento_kit(v_kit1);
    if v_n <> 2
       or (select recebido_em from kits_inseminacao where id = v_kit1) is null
       or exists (select 1 from entregas_doses where kit_id = v_kit1 and recebido_em is null) then
      raise exception 'FALHOU [0074]: confirmar o kit deveria confirmar as 2 doses dele (veio %)', v_n;
    end if;
    begin
      perform confirmar_recebimento_kit(v_kit1);
      raise exception 'FALHOU [0074]: confirmar duas vezes deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%já foi confirmado%' then raise exception 'FALHOU [0074]: erro inesperado: %', sqlerrm; end if;
    end;

    -- abastecimento do kit com a fazenda: vira despesa dela; foto fora da pasta do kit é recusada
    v_ab := registrar_abastecimento_kit(v_kit1, _hoje_fazenda(), 40, 150, 'kit/' || v_kit1 || '/a.jpg');
    if v_ab.propriedade_id <> v_propriedade_id or v_ab.kit_id <> v_kit1 or v_ab.financeiro_id is null then
      raise exception 'FALHOU [0074]: abastecimento do kit da fazenda deveria lançar a despesa (veio %)', row_to_json(v_ab);
    end if;
    begin
      perform registrar_abastecimento_kit(v_kit1, _hoje_fazenda(), 40, 150, v_propriedade_id || '/b.jpg');
      raise exception 'FALHOU [0074]: foto fora da pasta do kit deveria ser recusada';
    exception when others then
      if sqlerrm not ilike '%foto%obrigatória%' then raise exception 'FALHOU [0074]: erro inesperado: %', sqlerrm; end if;
    end;

    -- cessão nova: o recebimento anterior deixa de valer
    update kits_inseminacao set cedido_em = _hoje_fazenda() - 1 where id = v_kit1;
    if (select recebido_em from kits_inseminacao where id = v_kit1) is not null then
      raise exception 'FALHOU [0074]: cessão nova deveria zerar o recebimento';
    end if;

    -- kit com técnico: abastecimento sem fazenda e sem despesa; alerta passados 60 dias
    insert into auth.users (id, email) values (gen_random_uuid(), '__tecnico_kit__@exemplo.invalid') returning id into v_tec;
    insert into kits_inseminacao (entidade_id, patrimonio, tecnico_id, cedido_em)
    values ((select entidade_id from kits_inseminacao where id = v_kit1), '__999.003-3', v_tec, _hoje_fazenda() - 90)
    returning id into v_kit3;
    perform set_config('request.jwt.claim.sub', v_tec::text, true);
    if not exists (select 1 from kits_comigo(v_propriedade_id) where id = v_kit3)
       or exists (select 1 from kits_comigo(v_propriedade_id) where id = v_kit1) then
      raise exception 'FALHOU [0074]: o técnico deveria ver só o kit dele';
    end if;
    begin
      perform registrar_abastecimento_kit(v_kit3, _hoje_fazenda() - 100, 30, 120, 'kit/' || v_kit3 || '/a.jpg');
      raise exception 'FALHOU [0074]: abastecimento de antes da cessão deveria ser recusado';
    exception when others then
      if sqlerrm not ilike '%não pode ser de antes%' then raise exception 'FALHOU [0074]: erro inesperado: %', sqlerrm; end if;
    end;
    v_ab := registrar_abastecimento_kit(v_kit3, _hoje_fazenda() - 80, 30, 120, 'kit/' || v_kit3 || '/a.jpg');
    if v_ab.propriedade_id is not null or v_ab.financeiro_id is not null then
      raise exception 'FALHOU [0074]: kit com técnico não tem fazenda nem despesa (veio %)', row_to_json(v_ab);
    end if;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);

    if (select dias from alertas_kits() where kit_id = v_kit3) <> 80
       or exists (select 1 from alertas_kits() where kit_id = v_kit1) then
      raise exception 'FALHOU [0074]: só o kit do técnico (80 dias) deveria alertar';
    end if;

    -- só o técnico do kit (ou a fazenda) apaga o abastecimento
    begin
      perform excluir_abastecimento_botijao(v_ab.id);
      raise exception 'FALHOU [0074]: quem não está com o kit não apaga o abastecimento';
    exception when others then
      if sqlerrm not ilike '%sem acesso%' then raise exception 'FALHOU [0074]: erro inesperado: %', sqlerrm; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_tec::text, true);
    perform excluir_abastecimento_botijao(v_ab.id);
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    -- sem nenhum abastecimento, conta desde a cessão
    if (select dias from alertas_kits() where kit_id = v_kit3) <> 90 then
      raise exception 'FALHOU [0074]: sem abastecimento o alerta conta desde a cessão';
    end if;

    -- fazenda com um kit: o abastecimento do botijão da fazenda (site antigo/WhatsApp) vai pro kit,
    -- e o alerta é o do kit, não o do botijão da fazenda
    insert into propriedades (nome_propriedade, nome_produtor) values ('__faz_0074__', 'x') returning id into v_faz;
    insert into kits_inseminacao (entidade_id, patrimonio, propriedade_id, cedido_em)
    values ((select entidade_id from kits_inseminacao where id = v_kit1), '__999.004-4', v_faz, _hoje_fazenda() - 100)
    returning id into v_kit4;
    v_ab := _registrar_abastecimento_botijao(v_faz, _hoje_fazenda() - 90, 10, 50, v_faz || '/x.jpg');
    if v_ab.kit_id is distinct from v_kit4 then
      raise exception 'FALHOU [0074]: abastecimento da fazenda com um kit deveria ir pro kit';
    end if;
    if (select dias from alertas_kits() where kit_id = v_kit4) <> 90
       or exists (select 1 from alertas_reprodutivos() where propriedade_id = v_faz and tipo = 'botijao_sem_abastecer') then
      raise exception 'FALHOU [0074]: fazenda com kit alerta pelo kit, uma vez só';
    end if;
  end;

  -- ============================================================
  -- cobertura que não segurou, pelo WhatsApp (0072)
  -- ============================================================

  declare
    v_vaca uuid;
    v_r jsonb;
  begin
    insert into vacas (propriedade_id, numero_identificacao, status_produtivo)
      values (v_propriedade_id, 97001, 'lactacao') returning id into v_vaca;
    insert into partos (vaca_id, data_parto) values (v_vaca, _hoje_fazenda() - 200);
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez) values (v_vaca, _hoje_fazenda() - 40, 'positivo');

    -- sem a marca: recusa com a explicação de 0052, nada muda
    v_r := bot_registrar_cobertura('5500000000001', 97001, _hoje_fazenda(), null);
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%perdeu a prenhez%' then
      raise exception 'FALHOU [0072]: cobertura em vaca prenhe sem a marca deveria ser recusada (veio %)', v_r;
    end if;

    -- com a marca: a anterior vira negativa e a nova entra
    v_r := bot_registrar_cobertura('5500000000001', 97001, _hoje_fazenda(), null, true);
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%não segurou%'
       or (select diagnostico_prenhez from coberturas where vaca_id = v_vaca and data_cobertura = _hoje_fazenda() - 40) <> 'negativo'
       or (select status_reprodutivo from vacas where id = v_vaca) <> 'vazia_em_servico' then
      raise exception 'FALHOU [0072]: "não segurou" deveria negativar a anterior e registrar a nova (veio %)', v_r;
    end if;

    -- mesma data de novo: recusa como repetida
    v_r := bot_registrar_cobertura('5500000000001', 97001, _hoje_fazenda(), null, true);
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike '%Já existe uma cobertura%' then
      raise exception 'FALHOU [0072]: cobertura repetida na mesma data deveria ser recusada (veio %)', v_r;
    end if;

    -- recusa da nova (data no futuro) desfaz o negativo da anterior
    update coberturas set diagnostico_prenhez = 'positivo' where vaca_id = v_vaca and data_cobertura = _hoje_fazenda();
    v_r := bot_registrar_cobertura('5500000000001', 97001, _hoje_fazenda() + 3, null, true);
    if (v_r->>'ok')::boolean
       or (select diagnostico_prenhez from coberturas where vaca_id = v_vaca and data_cobertura = _hoje_fazenda()) <> 'positivo' then
      raise exception 'FALHOU [0072]: cobertura recusada não deveria deixar a anterior negativa (veio %)', v_r;
    end if;
  end;

  -- ============================================================
  -- vaca que não está no cadastro: a resposta diz como cadastrar (0073)
  -- ============================================================

  declare
    v_r jsonb;
  begin
    v_r := bot_registrar_parto('5500000000001', 97999, _hoje_fazenda(), null, 'femea');
    if (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike 'Não encontrei a vaca 97999 no cadastro.%cadastra a vaca 97999%' then
      raise exception 'FALHOU [0073]: parto de vaca sem cadastro deveria orientar o cadastro (veio %)', v_r;
    end if;
    v_r := bot_registrar_cobertura('5500000000001', 97999, _hoje_fazenda(), null);
    if v_r->>'mensagem' not ilike '%cadastra a vaca 97999%' then
      raise exception 'FALHOU [0073]: cobertura de vaca sem cadastro deveria orientar o cadastro (veio %)', v_r;
    end if;
  end;

  -- ============================================================
  -- atendimento do WhatsApp no site: fila, lista, nome parecido, exclusão (0075)
  -- ============================================================

  declare
    v_r jsonb;
    v_conv jsonb;
    v_conv2 jsonb;
    v_ok boolean;
    v_vaca uuid;
    v_tel constant text := '5500000000001';
  begin
    -- ---------- fila ----------
    insert into usuarios_whatsapp (propriedade_id, telefone, ativo) values (v_propriedade_id, '5500000000777', false);

    v_r := bot_receber_mensagem('5599999999999@s.whatsapp.net', 'T75-0', 'texto', 'oi', 0);
    if v_r->>'situacao' <> 'desconhecido' or exists (select 1 from bot_mensagens where evolution_id = 'T75-0') then
      raise exception 'FALHOU [0075]: número não cadastrado deveria ser ignorado sem gravar (veio %)', v_r;
    end if;
    v_r := bot_receber_mensagem('5500000000777@s.whatsapp.net', 'T75-00', 'texto', 'oi', 0);
    if v_r->>'situacao' <> 'desativado' or v_r->>'mensagem' not ilike '%desativado%'
       or exists (select 1 from bot_mensagens where evolution_id = 'T75-00') then
      raise exception 'FALHOU [0075]: usuário desativado deveria receber o aviso sem gravar (veio %)', v_r;
    end if;

    v_r := bot_receber_mensagem(v_tel || '@s.whatsapp.net', 'T75-1', 'texto', 'vaca 12 deu 10', 0);
    if v_r->>'situacao' <> 'ok' or v_r->>'telefone' <> v_tel then
      raise exception 'FALHOU [0075]: mensagem do produtor deveria entrar na fila (veio %)', v_r;
    end if;
    v_r := bot_receber_mensagem(v_tel || '@s.whatsapp.net', 'T75-1', 'texto', 'vaca 12 deu 10', 0);
    if v_r->>'situacao' <> 'repetida' or (select count(*) from bot_mensagens where evolution_id = 'T75-1') <> 1 then
      raise exception 'FALHOU [0075]: webhook repetido não deveria gravar de novo (veio %)', v_r;
    end if;
    v_r := bot_receber_mensagem(v_tel || '@s.whatsapp.net', 'T75-2', 'audio', null, 0);
    if not (select midia_pendente from bot_mensagens where evolution_id = 'T75-2') then
      raise exception 'FALHOU [0075]: áudio deveria ficar com a mídia pendente';
    end if;

    -- a nossa conversa na frente de qualquer outra que o banco tenha
    update bot_conversas set responder_em = '2000-01-01' where telefone = v_tel;
    v_conv := bot_pegar_conversa(180);
    if v_conv->>'telefone' is distinct from v_tel or (v_conv->>'tentativas')::integer <> 1
       or v_conv->>'remote_jid' <> v_tel || '@s.whatsapp.net' then
      raise exception 'FALHOU [0075]: deveria pegar a conversa vencida (veio %)', v_conv;
    end if;
    v_conv2 := bot_pegar_conversa(180);
    if v_conv2->>'telefone' is not distinct from v_tel then
      raise exception 'FALHOU [0075]: conversa travada não pode ser pega de novo (veio %)', v_conv2;
    end if;

    -- chegou mensagem enquanto respondia: não encerra, continua na fila
    perform bot_receber_mensagem(v_tel || '@s.whatsapp.net', 'T75-3', 'texto', 'e a 15 deu 12', 0);
    v_ok := bot_concluir_conversa(v_tel, (v_conv->>'trava')::timestamptz);
    if v_ok or (select responder_em from bot_conversas where telefone = v_tel) is null then
      raise exception 'FALHOU [0075]: mensagem nova durante a resposta deveria manter a conversa na fila';
    end if;

    update bot_conversas set responder_em = '2000-01-01' where telefone = v_tel;
    v_conv := bot_pegar_conversa(180);
    -- erro passageiro: volta pra fila mais tarde, contando a tentativa
    v_ok := bot_concluir_conversa(v_tel, (v_conv->>'trava')::timestamptz, 30);
    if not v_ok or (select responder_em from bot_conversas where telefone = v_tel) <= clock_timestamp()
       or (select tentativas from bot_conversas where telefone = v_tel) <> 1 then
      raise exception 'FALHOU [0075]: adiar deveria devolver a conversa pra fila mais tarde';
    end if;

    update bot_conversas set responder_em = '2000-01-01' where telefone = v_tel;
    v_conv := bot_pegar_conversa(180);
    if (v_conv->>'tentativas')::integer <> 2 then
      raise exception 'FALHOU [0075]: a nova tentativa deveria contar 2 (veio %)', v_conv;
    end if;
    v_ok := bot_concluir_conversa(v_tel, (v_conv->>'trava')::timestamptz);
    if not v_ok or (select responder_em from bot_conversas where telefone = v_tel) is not null
       or (select tentativas from bot_conversas where telefone = v_tel) <> 0 then
      raise exception 'FALHOU [0075]: concluir deveria tirar a conversa da fila';
    end if;

    -- conversa assumida pelo gestor (0076): o agente não pega enquanto a pausa vale; acabou, pega
    perform bot_receber_mensagem(v_tel || '@s.whatsapp.net', 'T76-1', 'texto', 'quero falar com o técnico', 0);
    update bot_conversas set responder_em = '2000-01-01', humano_ate = clock_timestamp() + interval '1 hour'
      where telefone = v_tel;
    v_conv := bot_pegar_conversa(180);
    if v_conv->>'telefone' is not distinct from v_tel then
      raise exception 'FALHOU [0076]: conversa assumida pelo gestor não pode ir pro agente';
    end if;
    update bot_conversas set humano_ate = clock_timestamp() - interval '1 second' where telefone = v_tel;
    v_conv := bot_pegar_conversa(180);
    if v_conv->>'telefone' is distinct from v_tel then
      raise exception 'FALHOU [0076]: acabada a pausa, o agente responde o que ficou (veio %)', v_conv;
    end if;
    perform bot_concluir_conversa(v_tel, (v_conv->>'trava')::timestamptz);
    update bot_conversas set humano_ate = null where telefone = v_tel;

    -- assumir, responder e devolver: só gestor
    perform set_config('request.jwt.claim.sub', gen_random_uuid()::text, true);
    begin
      perform gestor_assumir_conversa(v_tel, true);
      raise exception 'FALHOU [0076]: quem não é gestor não assume conversa';
    exception when others then
      if sqlerrm not like 'apenas o gestor%' then raise; end if;
    end;
    perform set_config('request.jwt.claim.sub', v_usuario_id::text, true);
    insert into gestores (usuario_id) values (v_usuario_id) on conflict do nothing;
    v_r := gestor_assumir_conversa(v_tel, true);
    if not (v_r->>'ok')::boolean or (select humano_ate from bot_conversas where telefone = v_tel) <= clock_timestamp() then
      raise exception 'FALHOU [0076]: assumir deveria pausar o agente (veio %)', v_r;
    end if;
    v_r := gestor_gravar_resposta(v_tel, 'Oi, aqui é o técnico. Já te ligo.');
    if not (v_r->>'ok')::boolean
       or not exists (select 1 from bot_mensagens where telefone = v_tel and direcao = 'saida' and autor_id = v_usuario_id) then
      raise exception 'FALHOU [0076]: a resposta do gestor deveria ficar na conversa com o autor (veio %)', v_r;
    end if;
    if not (select aguardando = false and humano_ate is not null from gestor_listar_conversas() where telefone = v_tel) then
      raise exception 'FALHOU [0076]: a lista deveria mostrar a conversa respondida e com o gestor';
    end if;
    if (select autor_nome from gestor_ler_conversa(v_tel) order by id desc limit 1) is null then
      raise exception 'FALHOU [0076]: a resposta do gestor deveria vir com o nome do autor';
    end if;
    v_r := gestor_assumir_conversa(v_tel, false);
    if (select humano_ate from bot_conversas where telefone = v_tel) is not null then
      raise exception 'FALHOU [0076]: devolver deveria tirar a pausa';
    end if;

    -- 0077: número ativo que nunca falou com o agente também aparece na lista, sem conversa
    insert into usuarios_whatsapp (propriedade_id, telefone) values (v_propriedade_id, '5585900007707');
    if not exists (select 1 from gestor_listar_conversas()
                   where telefone = _telefone_chave('5585900007707') and not tem_conversa) then
      raise exception 'FALHOU [0077]: número sem conversa deveria aparecer na lista';
    end if;
    if not (select tem_conversa and mensagens_7d >= 1 from gestor_listar_conversas() where telefone = v_tel) then
      raise exception 'FALHOU [0077]: a conversa deveria vir com tem_conversa e as mensagens da semana';
    end if;
    update usuarios_whatsapp set ativo = false where telefone = '5585900007707';
    if exists (select 1 from gestor_listar_conversas() where telefone = _telefone_chave('5585900007707')) then
      raise exception 'FALHOU [0077]: número desativado sem conversa não entra na lista';
    end if;

    -- ---------- lista de vacas ----------
    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo)
      values (v_propriedade_id, 98001, 'Meias Branca', 'lactacao') returning id into v_vaca;
    insert into partos (vaca_id, data_parto) values (v_vaca, _hoje_fazenda() - 300);
    -- parto previsto daqui a 70 dias: secar daqui a 10
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez, touro_semen)
      values (v_vaca, _hoje_fazenda() - 213, 'positivo', 'Ramiro');

    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo)
      values (v_propriedade_id, 98002, 'Juliete', 'lactacao') returning id into v_vaca;
    insert into partos (vaca_id, data_parto) values (v_vaca, _hoje_fazenda() - 100);
    insert into coberturas (vaca_id, data_cobertura, diagnostico_prenhez)
      values (v_vaca, _hoje_fazenda() - 40, 'pendente');

    insert into vacas (propriedade_id, numero_identificacao, nome, status_produtivo)
      values (v_propriedade_id, 98003, 'Marquise', 'novilha');

    v_r := bot_listar_vacas(v_tel, 'para_secar');
    if not (v_r->>'ok')::boolean
       or not exists (select 1 from jsonb_array_elements(v_r->'vacas') x
                      where (x->>'numero')::int = 98001 and x->>'touro' = 'Ramiro'
                        and (x->>'secar_em')::date = _hoje_fazenda() + 10
                        and (x->>'parto_previsto')::date = _hoje_fazenda() + 70)
       or exists (select 1 from jsonb_array_elements(v_r->'vacas') x where (x->>'numero')::int in (98002, 98003)) then
      raise exception 'FALHOU [0075]: "pra secar" deveria trazer só a 98001, com touro e datas (veio %)', v_r;
    end if;
    v_r := bot_listar_vacas(v_tel, 'aguardando_diagnostico');
    if not exists (select 1 from jsonb_array_elements(v_r->'vacas') x
                   where (x->>'numero')::int = 98002 and (x->>'dias_desde_cobertura')::int = 40)
       or exists (select 1 from jsonb_array_elements(v_r->'vacas') x where (x->>'numero')::int = 98001) then
      raise exception 'FALHOU [0075]: "aguardando diagnóstico" deveria trazer a 98002 (veio %)', v_r;
    end if;
    v_r := bot_listar_vacas(v_tel, 'novilhas');
    if not exists (select 1 from jsonb_array_elements(v_r->'vacas') x where (x->>'numero')::int = 98003)
       or exists (select 1 from jsonb_array_elements(v_r->'vacas') x where (x->>'numero')::int in (98001, 98002)) then
      raise exception 'FALHOU [0075]: filtro de novilhas (veio %)', v_r;
    end if;
    v_r := bot_listar_vacas(v_tel, 'qualquer_coisa');
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0075]: filtro desconhecido deveria ser recusado (veio %)', v_r;
    end if;
    v_r := bot_listar_vacas('5599999999999', 'todas');
    if (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0075]: telefone sem fazenda não lista vacas (veio %)', v_r;
    end if;

    -- ---------- nome parecido ----------
    if _distancia_edicao('juliette', 'juliete') <> 1 or _distancia_edicao('casa', 'casa') <> 0
       or _distancia_edicao('', 'abc') <> 3 or _distancia_edicao('kitten', 'sitting') <> 3 then
      raise exception 'FALHOU [0075]: distância de edição';
    end if;
    v_r := bot_buscar_vaca(v_tel, 'Meias brancas');
    if jsonb_array_length(v_r->'exatas') <> 0 or (v_r->'parecidas'->0->>'numero')::int <> 98001 then
      raise exception 'FALHOU [0075]: "Meias brancas" deveria sugerir a Meias Branca (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, 'JULIETTE');
    if (v_r->'parecidas'->0->>'numero')::int <> 98002 then
      raise exception 'FALHOU [0075]: "Juliette" deveria sugerir a Juliete (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, 'Marquezine');
    if not exists (select 1 from jsonb_array_elements(v_r->'parecidas') x where (x->>'numero')::int = 98003) then
      raise exception 'FALHOU [0075]: "Marquezine" deveria sugerir a Marquise (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, 'bezerro da juliete');
    if not exists (select 1 from jsonb_array_elements(v_r->'parecidas') x where (x->>'numero')::int = 98002) then
      raise exception 'FALHOU [0075]: nome dentro da frase deveria ser sugerido (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, '  a meias  BRANCA ');
    if (v_r->'exatas'->0->>'numero')::int <> 98001 or jsonb_array_length(v_r->'parecidas') <> 0 then
      raise exception 'FALHOU [0075]: nome exato deveria vir em exatas (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, 'vaca 98002');
    if (v_r->'exatas'->0->>'nome') <> 'Juliete' then
      raise exception 'FALHOU [0075]: "vaca 98002" deveria achar pelo número (veio %)', v_r;
    end if;
    v_r := bot_buscar_vaca(v_tel, 'xyzxyzxyzq');
    if jsonb_array_length(v_r->'exatas') <> 0 or jsonb_array_length(v_r->'parecidas') <> 0 then
      raise exception 'FALHOU [0075]: nome sem semelhança não deveria sugerir nada (veio %)', v_r;
    end if;

    -- ---------- exclusão em duas etapas ----------
    v_r := bot_registrar_leite(v_tel, 98002, 7, _hoje_fazenda(), 'manha');
    if not (v_r->>'ok')::boolean then
      raise exception 'FALHOU [0075]: preparo — leite da 98002 (veio %)', v_r;
    end if;

    -- NÃO: cancela, o leite fica
    v_r := bot_preparar_exclusao(v_tel, 'leite',
      jsonb_build_object('nome_vaca', 'juliete', 'data', _hoje_fazenda(), 'periodo', 'manha'));
    if not (v_r->>'ok')::boolean or v_r->>'mensagem' not ilike 'Confirma excluir%'
       or not exists (select 1 from bot_exclusoes_pendentes where telefone = v_tel and tipo = 'leite') then
      raise exception 'FALHOU [0075]: preparar a exclusão deveria perguntar e guardar a pendência (veio %)', v_r;
    end if;
    v_r := bot_confirmar_exclusao(v_tel, false);
    if not (v_r->>'pendente')::boolean or v_r->>'mensagem' not ilike '%cancelada%'
       or not exists (select 1 from controle_leite c join vacas v on v.id = c.vaca_id where v.numero_identificacao = 98002 and v.propriedade_id = v_propriedade_id)
       or exists (select 1 from bot_exclusoes_pendentes where telefone = v_tel) then
      raise exception 'FALHOU [0075]: NÃO deveria cancelar sem apagar (veio %)', v_r;
    end if;

    -- pendência vencida: o SIM não apaga
    perform bot_preparar_exclusao(v_tel, 'leite', jsonb_build_object('numero_vaca', 98002, 'data', _hoje_fazenda(), 'periodo', 'manha'));
    update bot_exclusoes_pendentes set expira_em = clock_timestamp() - interval '1 minute' where telefone = v_tel;
    v_r := bot_confirmar_exclusao(v_tel, true);
    if (v_r->>'pendente')::boolean
       or not exists (select 1 from controle_leite c join vacas v on v.id = c.vaca_id where v.numero_identificacao = 98002 and v.propriedade_id = v_propriedade_id) then
      raise exception 'FALHOU [0075]: pendência vencida não pode apagar (veio %)', v_r;
    end if;

    -- SIM: apaga
    perform bot_preparar_exclusao(v_tel, 'leite', jsonb_build_object('numero_vaca', 98002, 'data', _hoje_fazenda(), 'periodo', 'manha'));
    v_r := bot_confirmar_exclusao(v_tel, true);
    if not (v_r->>'ok')::boolean
       or exists (select 1 from controle_leite c join vacas v on v.id = c.vaca_id where v.numero_identificacao = 98002 and v.propriedade_id = v_propriedade_id) then
      raise exception 'FALHOU [0075]: SIM deveria apagar o leite (veio %)', v_r;
    end if;
    -- sem pendência: o "sim" segue pro agente
    v_r := bot_confirmar_exclusao(v_tel, true);
    if (v_r->>'pendente')::boolean then
      raise exception 'FALHOU [0075]: sem pendência deveria devolver pendente=false (veio %)', v_r;
    end if;

    -- nada achado: não guarda pendência
    v_r := bot_preparar_exclusao(v_tel, 'leite', jsonb_build_object('numero_vaca', 98002, 'data', _hoje_fazenda() - 50));
    if (v_r->>'ok')::boolean or exists (select 1 from bot_exclusoes_pendentes where telefone = v_tel) then
      raise exception 'FALHOU [0075]: sem registro pra apagar não deveria guardar pendência (veio %)', v_r;
    end if;

    -- financeiro
    v_r := bot_registrar_financeiro(v_tel, 'despesa', 75, 'medicacao', _hoje_fazenda() - 2);
    v_r := bot_preparar_exclusao(v_tel, 'financeiro',
      jsonb_build_object('tipo', 'despesa', 'categoria', 'medicacao', 'data', _hoje_fazenda() - 2));
    if not (v_r->>'ok')::boolean or (select tipo from bot_exclusoes_pendentes where telefone = v_tel) <> 'financeiro' then
      raise exception 'FALHOU [0075]: preparar exclusão do financeiro (veio %)', v_r;
    end if;
    v_r := bot_confirmar_exclusao(v_tel, true);
    if not (v_r->>'ok')::boolean
       or exists (select 1 from financeiro where propriedade_id = v_propriedade_id and valor = 75
                    and categoria = 'medicacao' and data = _hoje_fazenda() - 2) then
      raise exception 'FALHOU [0075]: SIM deveria apagar o lançamento (veio %)', v_r;
    end if;
  end;

  raise notice 'TODOS OS TESTES PASSARAM';
end $$;

rollback;
