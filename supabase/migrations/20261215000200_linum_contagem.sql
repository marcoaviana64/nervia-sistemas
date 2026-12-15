-- Sistema Linum 3.10 — Contagem de estoque (pedido do Marco em 15/12/2026).
-- A estoquista imprime a folha da loja (grade cor × tamanho de cada peça, peças especiais também em grade, com o número
-- do sistema) e digita a contagem numa tela no mesmo formato. Decisões do Marco: mostra o número do sistema; a tela só
-- REGISTRA o que for digitado (não ajusta o estoque); pode ser feita em etapas (digita uma parte hoje, salva, continua
-- outro dia na mesma contagem). Cada contagem é de uma loja; uma aberta por loja. Dona e Estoque.
-- Cada cor/tamanho digitado guarda a quantidade do sistema NO MOMENTO da digitação (o estoque muda com as vendas) e quem
-- e quando digitou. Nada existente é alterado: tabelas e funções novas.

create table if not exists public.lin_contagens (
  id            bigint generated always as identity primary key,
  loja_id       uuid not null references public.lin_lojas(id),
  situacao      text not null default 'aberta' check (situacao in ('aberta', 'concluida', 'cancelada')),
  observacao    text not null default '',
  criado_por    uuid,
  criado_nome   text not null default '',
  criado_em     timestamptz not null default now(),
  encerrado_por uuid,
  encerrado_nome text not null default '',
  encerrado_em  timestamptz,
  motivo        text not null default ''
);
create unique index if not exists lin_contagens_uma_aberta on public.lin_contagens (loja_id) where situacao = 'aberta';

create table if not exists public.lin_contagem_itens (
  contagem_id   bigint not null references public.lin_contagens(id),
  variante_id   uuid not null references public.lin_variantes(id),
  contado       int not null check (contado >= 0 and contado <= 100000),
  sistema       int not null default 0,
  por_id        uuid,
  por_nome      text not null default '',
  em            timestamptz not null default now(),
  primary key (contagem_id, variante_id)
);

alter table public.lin_contagens enable row level security;
alter table public.lin_contagem_itens enable row level security;
revoke all on public.lin_contagens, public.lin_contagem_itens from anon, authenticated;
grant select on public.lin_contagens, public.lin_contagem_itens to authenticated;
drop policy if exists lin_contagens_ler on public.lin_contagens;
create policy lin_contagens_ler on public.lin_contagens for select to authenticated using ((select public.lin_controla_estoque()));
drop policy if exists lin_contagem_itens_ler on public.lin_contagem_itens;
create policy lin_contagem_itens_ler on public.lin_contagem_itens for select to authenticated using ((select public.lin_controla_estoque()));

-- nada se apaga; encerrada não muda (os itens só mudam pela lin_contagem_salvar, com a contagem aberta)
create or replace function public._lin_contagem_guarda() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'A contagem não se apaga'; end if;
  if old.situacao <> 'aberta' then raise exception 'Contagem encerrada não muda'; end if;
  return new;
end $$;
create or replace function public._lin_contagem_itens_guarda() returns trigger language plpgsql as $$
begin
  if exists (select 1 from public.lin_contagens where id = old.contagem_id and situacao <> 'aberta') then raise exception 'Contagem encerrada não muda'; end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
drop trigger if exists lin_contagens_guarda on public.lin_contagens;
create trigger lin_contagens_guarda before update or delete on public.lin_contagens for each row execute function public._lin_contagem_guarda();
drop trigger if exists lin_contagem_itens_guarda on public.lin_contagem_itens;
create trigger lin_contagem_itens_guarda before update or delete on public.lin_contagem_itens for each row execute function public._lin_contagem_itens_guarda();

create or replace function public.lin_contagem_abrir(p_loja uuid, p_obs text default '') returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  if not exists (select 1 from public.lin_lojas where id = p_loja) then raise exception 'Loja não encontrada'; end if;
  select id into v_id from public.lin_contagens where loja_id = p_loja and situacao = 'aberta';
  if v_id is not null then raise exception 'Já existe a contagem nº % aberta nesta loja: continue nela', v_id; end if;
  insert into public.lin_contagens (loja_id, observacao, criado_por, criado_nome)
  values (p_loja, left(coalesce(trim(p_obs), ''), 300), auth.uid(), public._lin_nome()) returning id into v_id;
  perform public.auditar('linum_contagem_aberta', null, jsonb_build_object('contagem', v_id, 'loja', public._lin_loja(p_loja),
    'observacao', coalesce(trim(p_obs), ''), 'papel_linum', public.lin_papel()));
  return v_id;
end $$;

-- grava só o que veio: [{variante_id, contado}]; contado vazio/nulo = tira o que tinha sido digitado
create or replace function public.lin_contagem_salvar(p_id bigint, p_itens jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; it jsonb; v_vid uuid; v_q int; n_grav int := 0; n_tir int := 0; v_txt text;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  select * into c from public.lin_contagens where id = p_id for update;
  if c.id is null then raise exception 'Contagem não encontrada'; end if;
  if c.situacao <> 'aberta' then raise exception 'A contagem nº % já foi encerrada', p_id; end if;
  if jsonb_typeof(p_itens) <> 'array' then raise exception 'Nada para gravar'; end if;
  if jsonb_array_length(p_itens) > 5000 then raise exception 'Grave no máximo 5.000 cores/tamanhos de uma vez'; end if;
  for it in select * from jsonb_array_elements(p_itens) loop
    v_vid := nullif(it ->> 'variante_id', '')::uuid;
    if v_vid is null or not exists (select 1 from public.lin_variantes where id = v_vid) then raise exception 'Cor/tamanho não encontrado'; end if;
    v_txt := nullif(trim(coalesce(it ->> 'contado', '')), '');
    if v_txt is null then
      delete from public.lin_contagem_itens where contagem_id = p_id and variante_id = v_vid;
      if found then n_tir := n_tir + 1; end if;
      continue;
    end if;
    if v_txt !~ '^\d{1,6}$' then raise exception 'Quantidade contada inválida: %', v_txt; end if;
    v_q := v_txt::int;
    insert into public.lin_contagem_itens (contagem_id, variante_id, contado, sistema, por_id, por_nome)
    values (p_id, v_vid, v_q, coalesce((select quantidade from public.lin_estoque where variante_id = v_vid and loja_id = c.loja_id), 0), auth.uid(), public._lin_nome())
    on conflict (contagem_id, variante_id) do update set contado = excluded.contado, sistema = excluded.sistema, por_id = excluded.por_id,
      por_nome = excluded.por_nome, em = now()
      where lin_contagem_itens.contado is distinct from excluded.contado;
    if found then n_grav := n_grav + 1; end if;
  end loop;
  if n_grav + n_tir > 0 then
    perform public.auditar('linum_contagem_digitada', null, jsonb_build_object('contagem', p_id, 'loja', public._lin_loja(c.loja_id),
      'gravados', n_grav, 'retirados', n_tir, 'papel_linum', public.lin_papel()));
  end if;
  return jsonb_build_object('gravados', n_grav, 'retirados', n_tir,
    'total', (select count(*) from public.lin_contagem_itens where contagem_id = p_id));
end $$;

create or replace function public.lin_contagem_encerrar(p_id bigint, p_acao text, p_motivo text default '') returns void
language plpgsql security definer set search_path = public as $$
declare c record;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  if p_acao not in ('concluir', 'cancelar') then raise exception 'Ação inválida'; end if;
  select * into c from public.lin_contagens where id = p_id for update;
  if c.id is null then raise exception 'Contagem não encontrada'; end if;
  if c.situacao <> 'aberta' then raise exception 'A contagem nº % já foi encerrada', p_id; end if;
  if p_acao = 'cancelar' and length(trim(coalesce(p_motivo, ''))) < 5 then raise exception 'Escreva o motivo do cancelamento'; end if;
  update public.lin_contagens set situacao = case when p_acao = 'concluir' then 'concluida' else 'cancelada' end,
    encerrado_por = auth.uid(), encerrado_nome = public._lin_nome(), encerrado_em = now(), motivo = coalesce(trim(p_motivo), '')
  where id = p_id;
  perform public.auditar(case when p_acao = 'concluir' then 'linum_contagem_concluida' else 'linum_contagem_cancelada' end, null,
    jsonb_build_object('contagem', p_id, 'loja', public._lin_loja(c.loja_id), 'motivo', coalesce(trim(p_motivo), ''), 'papel_linum', public.lin_papel(),
      'digitados', (select count(*) from public.lin_contagem_itens where contagem_id = p_id),
      'com_diferenca', (select count(*) from public.lin_contagem_itens where contagem_id = p_id and contado <> sistema)));
end $$;

revoke execute on function public.lin_contagem_abrir(uuid, text), public.lin_contagem_salvar(bigint, jsonb), public.lin_contagem_encerrar(bigint, text, text) from public, anon;
grant execute on function public.lin_contagem_abrir(uuid, text), public.lin_contagem_salvar(bigint, jsonb), public.lin_contagem_encerrar(bigint, text, text) to authenticated;
