-- Financeiro Nervia 1.1 (pedido do Marco em 02/12/2026: "pode seguir com os 3 itens, já tenho o extrato para ser importado
-- para dar baixa nos pagamentos"):
--   1) EXTRATO do banco (OFX) com conciliação: cada linha (entrada e saída) vira um item a conferir; ligar a uma conta a
--      pagar/receber em aberto dá a baixa com a data e o valor do banco; o que não estava lançado (tarifa, Pix avulso) é
--      lançado já pago a partir da linha; transferência entre contas; entradas de contrato continuam no app Contratos:
--      a mesma importação manda as entradas para o extrato do Contratos (ctr_extrato, mesma chave e FITID: o que já foi
--      importado lá não duplica) e a ligação a cobranças é feita pela ctr_conciliar (regras do Contratos).
--      A linha do extrato NÃO é movimento de saldo: o saldo continua vindo dos lançamentos, transferências, acertos e
--      recebimentos do Contratos; a conferência compara o saldo do app com o saldo final do arquivo (LEDGERBAL).
--   2) UNIDADES COBRADAS de cada item de preço (gastos × receita do ecossistema): quantas unidades pagam hoje.
--   3) Fluxo de caixa projetado: só tela (lê o que já existe).
-- Nada se apaga; toda escrita por função (só admin) com auditoria financeiro_*.

create table if not exists public.fin_extrato_importacoes (
  id           bigint generated always as identity primary key,
  conta_id     bigint not null references public.fin_contas,
  arquivo      text not null default '',
  de           date,
  ate          date,
  novos        int not null default 0,
  repetidos    int not null default 0,
  saldo_final  numeric(12,2),                -- LEDGERBAL do arquivo
  saldo_data   date,
  saldo_app    numeric(12,2),                -- saldo do app na data do LEDGERBAL, no momento da importação
  criado_em    timestamptz not null default now(),
  criado_nome  text
);

create table if not exists public.fin_extrato (
  id               bigint generated always as identity primary key,
  conta_id         bigint not null references public.fin_contas,
  data             date not null,
  valor            numeric(12,2) not null check (valor <> 0),   -- + entrada, − saída
  descricao        text not null default '',
  fitid            text not null default '',
  chave            text not null unique,
  importacao_id    bigint references public.fin_extrato_importacoes,
  ctr_extrato_id   bigint references public.ctr_extrato,          -- a mesma entrada no extrato do Contratos
  lancamento_id    bigint references public.fin_lancamentos,
  transferencia_id bigint references public.fin_transferencias,
  vinculo          text not null default '' check (vinculo in ('', 'baixa', 'ligado', 'lancado', 'transferencia', 'transferencia_ligada', 'ignorado')),
  ignorado_motivo  text not null default '',
  conciliado_em    timestamptz,
  conciliado_nome  text,
  criado_em        timestamptz not null default now(),
  check ((vinculo in ('baixa', 'ligado', 'lancado')) = (lancamento_id is not null)),
  check ((vinculo in ('transferencia', 'transferencia_ligada')) = (transferencia_id is not null)),
  check ((vinculo = 'ignorado') = (ignorado_motivo <> ''))
);
create index if not exists fin_extrato_conta_data on public.fin_extrato (conta_id, data);
create unique index if not exists fin_extrato_fitid on public.fin_extrato (conta_id, fitid) where fitid <> '';
create unique index if not exists fin_extrato_lanc on public.fin_extrato (lancamento_id) where lancamento_id is not null;
create unique index if not exists fin_extrato_transf on public.fin_extrato (conta_id, transferencia_id) where transferencia_id is not null;

-- unidades cobradas por item de preço (quantas pagam hoje); o "no sistema" é calculado na tela, só como referência
create table if not exists public.fin_unidades (
  item_id        text primary key references public.preco_itens,
  quantidade     numeric(10,2) not null default 0 check (quantidade >= 0),
  obs            text not null default '',
  atualizado_em  timestamptz not null default now(),
  atualizado_nome text
);

drop trigger if exists fin_extrato_sem_apagar on public.fin_extrato;
create trigger fin_extrato_sem_apagar before delete on public.fin_extrato for each row execute function public._fin_sem_apagar();
drop trigger if exists fin_extrato_imp_imutavel on public.fin_extrato_importacoes;
create trigger fin_extrato_imp_imutavel before update or delete on public.fin_extrato_importacoes for each row
  when (current_setting('fin.imp', true) is distinct from 'sim') execute function public._fin_somente_inclusao();

do $$
declare t text;
begin
  foreach t in array array['fin_extrato', 'fin_extrato_importacoes', 'fin_unidades'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t || '_ler', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.eh_admin()))', t || '_ler', t);
    execute format('revoke insert, update, delete, truncate on public.%I from anon, authenticated', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;

-- baixa desfeita ou transferência cancelada por fora (na ficha do lançamento / da transferência): a linha do extrato
-- volta a "a conferir", para o extrato nunca apontar para um pagamento que não existe mais
create or replace function public._fin_extrato_soltar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- (cada tabela no seu if: o plpgsql não deixa ler old.pago_em numa linha de transferência)
  if tg_table_name = 'fin_lancamentos' then
    if old.pago_em is not null and new.pago_em is null then
      update public.fin_extrato set vinculo = '', lancamento_id = null, conciliado_em = null, conciliado_nome = null where lancamento_id = new.id;
    end if;
  else
    if old.cancelado_em is null and new.cancelado_em is not null then
      update public.fin_extrato set vinculo = '', transferencia_id = null, conciliado_em = null, conciliado_nome = null where transferencia_id = new.id;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public._fin_extrato_soltar() from public, anon, authenticated;
drop trigger if exists fin_lancamentos_extrato on public.fin_lancamentos;
create trigger fin_lancamentos_extrato after update of pago_em on public.fin_lancamentos for each row execute function public._fin_extrato_soltar();
drop trigger if exists fin_transferencias_extrato on public.fin_transferencias;
create trigger fin_transferencias_extrato after update of cancelado_em on public.fin_transferencias for each row execute function public._fin_extrato_soltar();

-- ---------------------------------------------------------------- importar
-- p = {conta_id, arquivo, saldo_final, saldo_data, ctr_conta (nome da conta no Contratos),
--      linhas: [{data, valor (+/−), descricao, fitid, chave, ctr_chave (só entradas: chave no formato do Contratos)}]}
-- Repetida = mesma chave ou mesmo FITID na conta. Se a conta é a dos recebimentos do Contratos, as entradas vão também para
-- o extrato do Contratos (ctr_extrato_importar; repetidas lá são puladas) e a linha guarda o vínculo (ctr_extrato_id).
create or replace function public.fin_extrato_importar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_conta bigint := nullif(p ->> 'conta_id', '')::bigint; k public.fin_contas; cf public.fin_config; v_imp bigint; l jsonb;
  v_novos int := 0; v_rep int := 0; v_de date; v_ate date; v_ctr jsonb := '[]'; v_ctr_res jsonb; v_id bigint; v_ids bigint[] := '{}';
  v_sd date := nullif(p ->> 'saldo_data', '')::date;
begin
  perform public._fin_admin();
  select * into k from public.fin_contas where id = v_conta;
  if not found then raise exception 'Escolha a conta do extrato.'; end if;
  if jsonb_typeof(p -> 'linhas') is distinct from 'array' or jsonb_array_length(p -> 'linhas') = 0 then raise exception 'Nenhum lançamento no arquivo.'; end if;
  select * into cf from public.fin_config where id = 1;
  insert into public.fin_extrato_importacoes (conta_id, arquivo, saldo_final, saldo_data, criado_nome)
  values (v_conta, coalesce(p ->> 'arquivo', ''), nullif(p ->> 'saldo_final', '')::numeric, v_sd, public._fin_quem())
  returning id into v_imp;
  for l in select * from jsonb_array_elements(p -> 'linhas') loop
    if (l ->> 'data') is null or coalesce(l ->> 'chave', '') = '' or coalesce((l ->> 'valor')::numeric, 0) = 0 then
      raise exception 'Lançamento do arquivo sem data, chave ou valor.';
    end if;
    if exists (select 1 from public.fin_extrato e where e.chave = l ->> 'chave'
                 or (coalesce(l ->> 'fitid', '') <> '' and e.conta_id = v_conta and e.fitid = l ->> 'fitid')) then
      v_rep := v_rep + 1; continue;
    end if;
    insert into public.fin_extrato (conta_id, data, valor, descricao, fitid, chave, importacao_id)
    values (v_conta, (l ->> 'data')::date, (l ->> 'valor')::numeric, coalesce(l ->> 'descricao', ''), coalesce(l ->> 'fitid', ''), l ->> 'chave', v_imp)
    returning id into v_id;
    v_ids := v_ids || v_id; v_novos := v_novos + 1;
    v_de := least(v_de, (l ->> 'data')::date); v_ate := greatest(v_ate, (l ->> 'data')::date);
    if (l ->> 'valor')::numeric > 0 and coalesce(l ->> 'ctr_chave', '') <> '' then
      v_ctr := v_ctr || jsonb_build_array(jsonb_build_object('data', l ->> 'data', 'valor', l ->> 'valor', 'descricao', coalesce(l ->> 'descricao', ''),
        'fitid', coalesce(l ->> 'fitid', ''), 'chave', l ->> 'ctr_chave', 'fin', v_id));
    end if;
  end loop;
  -- entradas da conta dos contratos → extrato do Contratos (mesma chave/FITID do Contratos: o que já está lá não duplica)
  if cf.ctr_empresa_id is not null and cf.conta_contratos = v_conta then
    if jsonb_array_length(v_ctr) > 0 then
      v_ctr_res := public.ctr_extrato_importar(jsonb_build_object('empresa_id', cf.ctr_empresa_id, 'arquivo', coalesce(p ->> 'arquivo', '') || ' (pelo Financeiro)',
        'conta', coalesce(nullif(trim(p ->> 'ctr_conta'), ''), 'banco'), 'saldo_final', p ->> 'saldo_final', 'saldo_data', p ->> 'saldo_data', 'linhas', v_ctr));
    end if;
    -- liga as entradas (novas e antigas sem vínculo) à linha do Contratos pela chave ou pelo FITID
    update public.fin_extrato e set ctr_extrato_id = x.id
      from public.ctr_extrato x
     where e.conta_id = v_conta and e.valor > 0 and e.ctr_extrato_id is null and x.empresa_id = cf.ctr_empresa_id
       and x.data = e.data and x.valor = e.valor
       and ((e.fitid <> '' and x.fitid = e.fitid) or x.chave in (select c ->> 'chave' from jsonb_array_elements(v_ctr) c where (c ->> 'fin')::bigint = e.id));
  end if;
  perform set_config('fin.imp', 'sim', true);
  update public.fin_extrato_importacoes set novos = v_novos, repetidos = v_rep, de = v_de, ate = v_ate,
    saldo_app = case when v_sd is not null then public._fin_saldo(v_conta, v_sd) end where id = v_imp;
  perform set_config('fin.imp', '', true);
  perform public._fin_auditar('financeiro_extrato_importado', jsonb_build_object('conta', k.nome, 'arquivo', coalesce(p ->> 'arquivo', ''),
    'novos', v_novos, 'repetidos', v_rep, 'de', v_de, 'ate', v_ate, 'saldo_final', p ->> 'saldo_final', 'saldo_data', v_sd,
    'contratos', v_ctr_res));
  return jsonb_build_object('importacao', v_imp, 'novos', v_novos, 'repetidos', v_rep, 'contratos', v_ctr_res,
    'saldo_app', case when v_sd is not null then public._fin_saldo(v_conta, v_sd) end);
end $$;

-- ---------------------------------------------------------------- conciliar
create or replace function public._fin_extrato_livre(p_id bigint) returns public.fin_extrato
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato;
begin
  select * into e from public.fin_extrato where id = p_id for update;
  if not found then raise exception 'Linha do extrato não encontrada.'; end if;
  if e.vinculo <> '' then raise exception 'Esta linha do extrato já foi conferida (desfaça antes de ligar de novo).'; end if;
  if e.ctr_extrato_id is not null and exists (select 1 from public.ctr_cobrancas where extrato_id = e.ctr_extrato_id) then
    raise exception 'Esta entrada já está ligada a cobranças no app Contratos.';
  end if;
  return e;
end $$;

create or replace function public._fin_extrato_marcar(p_id bigint, p_vinculo text, p_lanc bigint, p_transf bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.fin_extrato set vinculo = p_vinculo, lancamento_id = p_lanc, transferencia_id = p_transf, ignorado_motivo = coalesce(p_motivo, ''),
    conciliado_em = case when p_vinculo = '' then null else now() end, conciliado_nome = case when p_vinculo = '' then null else public._fin_quem() end
  where id = p_id;
end $$;

-- liga a linha a uma conta a pagar (saída) ou a receber (entrada):
--   em aberto → dá a baixa com a data, o valor do banco e a conta do extrato (valor diferente do previsto exige observação);
--   já baixada à mão na mesma conta → só liga, se o valor bater e a data estiver a até 5 dias.
create or replace function public.fin_extrato_ligar(p_extrato bigint, p_lancamento bigint, p_obs text default '') returns void
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato; l public.fin_lancamentos; v_val numeric; v_obs text := coalesce(trim(p_obs), '');
begin
  perform public._fin_admin();
  e := public._fin_extrato_livre(p_extrato);
  select * into l from public.fin_lancamentos where id = p_lancamento for update;
  if not found then raise exception 'Lançamento não encontrado.'; end if;
  if l.cancelado_em is not null then raise exception 'Lançamento cancelado.'; end if;
  if (e.valor < 0) <> (l.tipo = 'pagar') then
    raise exception '%', case when e.valor < 0 then 'Saída do banco só se liga a conta a pagar.' else 'Entrada do banco só se liga a conta a receber.' end;
  end if;
  if exists (select 1 from public.fin_extrato where lancamento_id = p_lancamento) then raise exception 'Este lançamento já está ligado a outra linha do extrato.'; end if;
  v_val := abs(e.valor);
  if l.pago_em is null then
    if abs(v_val - l.valor) > 0.05 and length(v_obs) < 3 then
      raise exception 'O valor do banco (R$ %) é diferente do previsto (R$ %): explique na observação (ex.: multa, desconto).', v_val, l.valor;
    end if;
    perform public.fin_lancamento_pagar(l.id, e.data, v_val, e.conta_id, v_obs);
    perform public._fin_extrato_marcar(e.id, 'baixa', l.id, null, '');
  else
    if l.conta_pago_id <> e.conta_id then raise exception 'Este lançamento foi baixado em outra conta (%).', (select nome from public.fin_contas where id = l.conta_pago_id); end if;
    if abs(l.valor_pago - v_val) > 0.05 then raise exception 'O valor pago no app (R$ %) é diferente do banco (R$ %): desfaça a baixa e ligue de novo.', l.valor_pago, v_val; end if;
    if abs(l.pago_em - e.data) > 5 then raise exception 'A baixa do app (%) está longe da data do banco (%).', to_char(l.pago_em, 'DD/MM/YYYY'), to_char(e.data, 'DD/MM/YYYY'); end if;
    perform public._fin_extrato_marcar(e.id, 'ligado', l.id, null, '');
  end if;
  perform public._fin_auditar('financeiro_extrato_ligado', jsonb_build_object('extrato_id', e.id, 'data', e.data, 'valor', e.valor, 'descricao', e.descricao,
    'lancamento_id', l.id, 'lancamento', l.descricao, 'deu_baixa', l.pago_em is null, 'obs', nullif(v_obs, '')));
end $$;

-- o que não estava lançado (tarifa, Pix avulso, aporte): vira lançamento já pago/recebido com os dados do banco
-- p = {descricao, contraparte, categoria_id, obs}
create or replace function public.fin_extrato_lancar(p_extrato bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato; v_id bigint;
begin
  perform public._fin_admin();
  e := public._fin_extrato_livre(p_extrato);
  v_id := public.fin_lancamento_salvar(jsonb_build_object('tipo', case when e.valor < 0 then 'pagar' else 'receber' end,
    'descricao', coalesce(nullif(trim(p ->> 'descricao'), ''), nullif(e.descricao, ''), 'Lançamento do extrato'), 'contraparte', coalesce(p ->> 'contraparte', ''),
    'categoria_id', p ->> 'categoria_id', 'conta_id', e.conta_id, 'vencimento', e.data, 'valor', abs(e.valor), 'obs', coalesce(p ->> 'obs', ''),
    'pago_em', e.data, 'valor_pago', abs(e.valor), 'conta_pago_id', e.conta_id));
  perform public._fin_extrato_marcar(e.id, 'lancado', v_id, null, '');
  perform public._fin_auditar('financeiro_extrato_lancado', jsonb_build_object('extrato_id', e.id, 'data', e.data, 'valor', e.valor, 'descricao', e.descricao,
    'lancamento_id', v_id, 'categoria', (select nome from public.fin_categorias where id = nullif(p ->> 'categoria_id', '')::bigint)));
  return v_id;
end $$;

-- transferência entre contas: liga a uma existente (mesmo valor, esta conta do lado certo, até 5 dias, ainda não ligada nesta conta)
-- ou cria uma nova com a data do banco
create or replace function public.fin_extrato_transferir(p_extrato bigint, p_outra_conta bigint, p_transferencia bigint default null, p_descricao text default '')
returns bigint language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato; t public.fin_transferencias; v_id bigint;
begin
  perform public._fin_admin();
  e := public._fin_extrato_livre(p_extrato);
  if p_transferencia is not null then
    select * into t from public.fin_transferencias where id = p_transferencia;
    if not found or t.cancelado_em is not null then raise exception 'Transferência não encontrada.'; end if;
    if t.valor <> abs(e.valor) or (e.valor < 0 and t.de_conta <> e.conta_id) or (e.valor > 0 and t.para_conta <> e.conta_id) then
      raise exception 'A transferência não bate com esta linha (valor ou conta).';
    end if;
    if abs(t.data - e.data) > 5 then raise exception 'A transferência é de outra data (%).', to_char(t.data, 'DD/MM/YYYY'); end if;
    if exists (select 1 from public.fin_extrato where transferencia_id = t.id and conta_id = e.conta_id) then raise exception 'Esta transferência já está ligada a outra linha.'; end if;
    perform public._fin_extrato_marcar(e.id, 'transferencia_ligada', t.id, t.id, '');
    v_id := t.id;
  else
    if p_outra_conta is null or p_outra_conta = e.conta_id then raise exception 'Escolha a outra conta da transferência.'; end if;
    v_id := public.fin_transferir(jsonb_build_object('de_conta', case when e.valor < 0 then e.conta_id else p_outra_conta end,
      'para_conta', case when e.valor < 0 then p_outra_conta else e.conta_id end, 'valor', abs(e.valor), 'data', e.data,
      'descricao', coalesce(nullif(trim(p_descricao), ''), e.descricao)));
    perform public._fin_extrato_marcar(e.id, 'transferencia', null, v_id, '');
  end if;
  perform public._fin_auditar('financeiro_extrato_transferencia', jsonb_build_object('extrato_id', e.id, 'data', e.data, 'valor', e.valor,
    'descricao', e.descricao, 'transferencia_id', v_id, 'criada', p_transferencia is null));
  return v_id;
end $$;

-- "não conta": a linha não muda o saldo do app (ex.: já registrada de outro jeito, anterior ao saldo inicial)
create or replace function public.fin_extrato_ignorar(p_extrato bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato;
begin
  perform public._fin_admin();
  if length(coalesce(trim(p_motivo), '')) < 5 then raise exception 'Informe o motivo (pelo menos 5 letras).'; end if;
  e := public._fin_extrato_livre(p_extrato);
  perform public._fin_extrato_marcar(e.id, 'ignorado', null, null, trim(p_motivo));
  perform public._fin_auditar('financeiro_extrato_ignorado', jsonb_build_object('extrato_id', e.id, 'data', e.data, 'valor', e.valor, 'descricao', e.descricao, 'motivo', trim(p_motivo)));
end $$;

-- desfaz a conferência e o que ela fez: baixa → desfaz a baixa; lançado → desfaz a baixa e cancela o lançamento;
-- transferência criada → cancela; ligado/transferência ligada/ignorado → só desliga
create or replace function public.fin_extrato_desfazer(p_extrato bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato;
begin
  perform public._fin_admin();
  if length(coalesce(trim(p_motivo), '')) < 5 then raise exception 'Informe o motivo (pelo menos 5 letras).'; end if;
  select * into e from public.fin_extrato where id = p_extrato for update;
  if not found then raise exception 'Linha do extrato não encontrada.'; end if;
  if e.vinculo = '' then
    if e.ctr_extrato_id is not null and exists (select 1 from public.ctr_cobrancas where extrato_id = e.ctr_extrato_id) then
      raise exception 'Esta entrada foi ligada no app Contratos: desfaça a baixa da cobrança lá.';
    end if;
    raise exception 'Esta linha não foi conferida.';
  end if;
  perform public._fin_extrato_marcar(e.id, '', null, null, '');
  if e.vinculo in ('baixa', 'lancado') and exists (select 1 from public.fin_lancamentos where id = e.lancamento_id and pago_em is not null) then
    perform public.fin_lancamento_desfazer(e.lancamento_id, 'extrato: ' || trim(p_motivo));
  end if;
  if e.vinculo = 'lancado' then perform public.fin_lancamento_cancelar(e.lancamento_id, 'extrato: ' || trim(p_motivo)); end if;
  if e.vinculo = 'transferencia' then perform public.fin_transferencia_cancelar(e.transferencia_id, 'extrato: ' || trim(p_motivo)); end if;
  perform public._fin_auditar('financeiro_extrato_desfeito', jsonb_build_object('extrato_id', e.id, 'data', e.data, 'valor', e.valor, 'descricao', e.descricao,
    'vinculo', e.vinculo, 'lancamento_id', e.lancamento_id, 'transferencia_id', e.transferencia_id, 'motivo', trim(p_motivo)));
end $$;

-- entrada de contrato: liga às cobranças pelo Contratos (mesmas regras e auditoria do Contratos)
create or replace function public.fin_extrato_contratos(p_extrato bigint, p_cobrancas bigint[], p_obs text default '') returns void
language plpgsql security definer set search_path = public as $$
declare e public.fin_extrato;
begin
  perform public._fin_admin();
  e := public._fin_extrato_livre(p_extrato);
  if e.ctr_extrato_id is null then raise exception 'Esta linha não está no extrato do Contratos (só as entradas da conta dos contratos).'; end if;
  perform public.ctr_conciliar(e.ctr_extrato_id, p_cobrancas, p_obs);
end $$;

-- ---------------------------------------------------------------- unidades cobradas (gastos × receita)
create or replace function public.fin_unidades_salvar(p_item text, p_quantidade numeric, p_obs text default null) returns void
language plpgsql security definer set search_path = public as $$
declare a public.fin_unidades; d public.fin_unidades;
begin
  perform public._fin_admin();
  if not exists (select 1 from public.preco_itens where id = p_item) then raise exception 'Item de preço não encontrado.'; end if;
  if p_quantidade is null or p_quantidade < 0 then raise exception 'Informe a quantidade (zero ou mais).'; end if;
  select * into a from public.fin_unidades where item_id = p_item for update;
  insert into public.fin_unidades (item_id, quantidade, obs, atualizado_em, atualizado_nome)
  values (p_item, p_quantidade, coalesce(p_obs, ''), now(), public._fin_quem())
  on conflict (item_id) do update set quantidade = excluded.quantidade, obs = coalesce(p_obs, fin_unidades.obs), atualizado_em = now(), atualizado_nome = excluded.atualizado_nome
  returning * into d;
  perform public._fin_auditar('financeiro_unidades_alteradas', jsonb_build_object('item', p_item,
    'antes', jsonb_build_object('quantidade', a.quantidade, 'obs', a.obs), 'depois', jsonb_build_object('quantidade', d.quantidade, 'obs', d.obs)));
end $$;

-- ---------------------------------------------------------------- permissões
do $$
declare f text;
begin
  foreach f in array array['_fin_extrato_livre(bigint)', '_fin_extrato_marcar(bigint, text, bigint, bigint, text)'] loop
    execute format('revoke execute on function public.%s from public, anon, authenticated', f);
  end loop;
  foreach f in array array['fin_extrato_importar(jsonb)', 'fin_extrato_ligar(bigint, bigint, text)', 'fin_extrato_lancar(bigint, jsonb)',
    'fin_extrato_transferir(bigint, bigint, bigint, text)', 'fin_extrato_ignorar(bigint, text)', 'fin_extrato_desfazer(bigint, text)',
    'fin_extrato_contratos(bigint, bigint[], text)', 'fin_unidades_salvar(text, numeric, text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

update public.apps set descricao = 'Custos, contas a pagar e a receber, extrato do banco, fluxo de caixa e saldo das contas da Nervia.' where id = 'financeiro';
