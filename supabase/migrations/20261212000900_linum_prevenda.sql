-- Sistema Linum 3.4 — PRÉ-VENDA (pedido do Marco em 12/12/2026: "na hora de lançar a venda, por alguma falha humana o
-- produto não está na loja (não foi feita a transferência), o preço não foi alterado no sistema, ou outra pessoa alterou o
-- preço com a janela de vendas aberta… proponho salvar como pré-venda, pedir as alterações e, depois de tudo conferido,
-- editar a pré-venda, que já tem salvo o que estava fazendo, e salvar a venda. Hoje já tive que cancelar depois de ter
-- vários produtos e o último não estava correto").
--
-- A pré-venda é só o rascunho da boleta: NÃO mexe no estoque, NÃO é venda (fora de totais, comissão, ranking, CRM e NF).
--   * lin_prevendas: o que estava na tela (dados jsonb: data, loja, vendedora, cliente, peças com quantidade/desconto/valor,
--     desconto geral, observação, pagamentos, crédito), o que precisa ser conferido (pendencia), total e nº de peças só
--     para a lista; situação aberta → vendida (venda_id) ou descartada (motivo). Nada se apaga.
--   * Leitura: quem criou, Dono/admin e Estoque (quem acerta preço, cadastro e transferência vê o que está pendente).
--     Escrita só pelas funções. Continuar/vender/descartar: quem criou ou o Dono.
--   * lin_prevenda_salvar(p): nova (id vazio) ou atualizar uma aberta.
--   * lin_prevenda_vender(id, p): registra a venda pela lin_venda_registrar (mesmas regras: estoque, preço, pagamentos) e
--     marca a pré-venda como vendida NA MESMA transação. Ao continuar, a tela relê os preços e o estoque de agora.
--   * lin_prevenda_descartar(id, motivo).
-- Auditoria: linum_prevenda_salva / _alterada / _vendida / _descartada.

create table if not exists public.lin_prevendas (
  id              bigint generated always as identity primary key,
  loja_id         uuid not null references public.lin_lojas(id),
  vendedora_id    uuid,
  cliente_id      uuid references public.lin_clientes(id),
  dados           jsonb not null check (jsonb_typeof(dados) = 'object'),
  pendencia       text not null default '' check (length(pendencia) <= 500),
  total           numeric(12,2) not null default 0,
  pecas           integer not null default 0,
  situacao        text not null default 'aberta' check (situacao in ('aberta', 'vendida', 'descartada')),
  venda_id        bigint references public.lin_vendas(id),
  motivo          text,
  criado_por      uuid not null default auth.uid(),
  criado_nome     text,
  criado_em       timestamptz not null default now(),
  atualizado_por  uuid,
  atualizado_nome text,
  atualizado_em   timestamptz,
  encerrado_por   uuid,
  encerrado_nome  text,
  encerrado_em    timestamptz
);
create index if not exists lin_prevendas_abertas on public.lin_prevendas (situacao, criado_em desc);

alter table public.lin_prevendas enable row level security;
revoke all on public.lin_prevendas from anon, authenticated;
grant select on public.lin_prevendas to authenticated;
drop policy if exists lin_prevendas_ler on public.lin_prevendas;
create policy lin_prevendas_ler on public.lin_prevendas for select to authenticated
  using ((select public.lin_eh_dono()) or (select public.lin_controla_estoque())
         or ((select public.lin_vende()) and criado_por = (select auth.uid())));

-- pré-venda não se apaga
create or replace function public._lin_prevendas_sem_apagar() returns trigger
language plpgsql as $$ begin raise exception 'Pré-venda não se apaga: descarte com o motivo'; end $$;
drop trigger if exists lin_prevendas_sem_apagar on public.lin_prevendas;
create trigger lin_prevendas_sem_apagar before delete or truncate on public.lin_prevendas
  for each statement execute function public._lin_prevendas_sem_apagar();

create or replace function public._lin_prevenda_resumo(p_dados jsonb) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(concat_ws(' ', nullif(x ->> 'q', '') || '×', p.referencia, v.cor, v.tamanho, nullif(v.edicao, ''))), '[]')
    from jsonb_array_elements(case when jsonb_typeof(p_dados -> 'itens') = 'array' then p_dados -> 'itens' else '[]' end) x
    left join public.lin_variantes v on v.id = nullif(x ->> 'vid', '')::uuid
    left join public.lin_produtos p on p.id = v.produto_id
$$;
revoke execute on function public._lin_prevenda_resumo(jsonb) from public, anon, authenticated;

create or replace function public._lin_prevenda_pode(r public.lin_prevendas) returns void
language plpgsql security definer set search_path = public as $$
begin
  if r.id is null then raise exception 'Pré-venda não encontrada'; end if;
  if r.situacao <> 'aberta' then raise exception 'Esta pré-venda já foi %', case r.situacao when 'vendida' then 'vendida (venda nº ' || r.venda_id || ')' else 'descartada' end; end if;
  if not (public.lin_eh_dono() or (public.lin_vende() and r.criado_por = auth.uid())) then
    raise exception 'Só quem fez a pré-venda (ou a Dona) pode continuar, vender ou descartar';
  end if;
end $$;
revoke execute on function public._lin_prevenda_pode(public.lin_prevendas) from public, anon, authenticated;

-- p = {id?, loja_id, vendedora_id?, cliente_id?, pendencia, total, dados {...}}
create or replace function public.lin_prevenda_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare r public.lin_prevendas; v_id bigint := nullif(p ->> 'id', '')::bigint; v_dados jsonb := p -> 'dados';
        v_loja uuid := nullif(p ->> 'loja_id', '')::uuid; v_cli uuid := nullif(p ->> 'cliente_id', '')::uuid;
        v_pend text := left(trim(coalesce(p ->> 'pendencia', '')), 500); v_pecas int; v_total numeric;
begin
  if not public.lin_vende() then raise exception 'Seu login não tem acesso ao Sistema Linum. Fale com a Nervia.'; end if;
  if jsonb_typeof(v_dados) is distinct from 'object' then raise exception 'Pré-venda sem dados'; end if;
  if v_loja is null or not exists (select 1 from public.lin_lojas where id = v_loja) then raise exception 'Escolha a loja'; end if;
  if v_cli is not null and not exists (select 1 from public.lin_clientes where id = v_cli) then raise exception 'Cliente não encontrada'; end if;
  if jsonb_typeof(v_dados -> 'itens') is distinct from 'array' or jsonb_array_length(v_dados -> 'itens') = 0 then
    raise exception 'Acrescente ao menos uma peça antes de salvar a pré-venda';
  end if;
  if length(v_pend) < 3 then raise exception 'Escreva o que precisa ser conferido (ex.: preço da A12 errado, peça está na Gávea)'; end if;
  select coalesce(sum(greatest(coalesce(nullif(x ->> 'q', '')::numeric, 0), 0)), 0)::int into v_pecas from jsonb_array_elements(v_dados -> 'itens') x;
  v_total := coalesce(nullif(p ->> 'total', '')::numeric, 0);

  if v_id is null then
    insert into public.lin_prevendas (loja_id, vendedora_id, cliente_id, dados, pendencia, total, pecas, criado_por, criado_nome)
    values (v_loja, coalesce(nullif(p ->> 'vendedora_id', '')::uuid, auth.uid()), v_cli, v_dados, v_pend, v_total, v_pecas, auth.uid(), public._lin_nome())
    returning * into r;
    perform public._lin_auditar('linum_prevenda_salva', null, jsonb_build_object('prevenda', r.id, 'loja', public._lin_loja(v_loja),
      'cliente', (select nome from public.lin_clientes where id = v_cli), 'pendencia', v_pend, 'total', v_total, 'pecas', public._lin_prevenda_resumo(v_dados)));
    return r.id;
  end if;

  select * into r from public.lin_prevendas where id = v_id for update;
  perform public._lin_prevenda_pode(r);
  update public.lin_prevendas set loja_id = v_loja, vendedora_id = coalesce(nullif(p ->> 'vendedora_id', '')::uuid, vendedora_id), cliente_id = v_cli,
         dados = v_dados, pendencia = v_pend, total = v_total, pecas = v_pecas,
         atualizado_por = auth.uid(), atualizado_nome = public._lin_nome(), atualizado_em = now()
   where id = v_id;
  perform public._lin_auditar('linum_prevenda_alterada', null, jsonb_build_object('prevenda', v_id, 'loja', public._lin_loja(v_loja),
    'antes', jsonb_build_object('pendencia', r.pendencia, 'total', r.total, 'pecas', public._lin_prevenda_resumo(r.dados), 'cliente', (select nome from public.lin_clientes where id = r.cliente_id)),
    'depois', jsonb_build_object('pendencia', v_pend, 'total', v_total, 'pecas', public._lin_prevenda_resumo(v_dados), 'cliente', (select nome from public.lin_clientes where id = v_cli))));
  return v_id;
end $$;

-- registra a venda (mesmas regras da lin_venda_registrar) e fecha a pré-venda na mesma transação
create or replace function public.lin_prevenda_vender(p_id bigint, p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare r public.lin_prevendas; v_venda bigint;
begin
  if not public.lin_vende() then raise exception 'Seu login não tem acesso ao Sistema Linum. Fale com a Nervia.'; end if;
  select * into r from public.lin_prevendas where id = p_id for update;
  perform public._lin_prevenda_pode(r);
  v_venda := public.lin_venda_registrar(p);
  update public.lin_prevendas set situacao = 'vendida', venda_id = v_venda,
         encerrado_por = auth.uid(), encerrado_nome = public._lin_nome(), encerrado_em = now()
   where id = p_id;
  perform public._lin_auditar('linum_prevenda_vendida', null, jsonb_build_object('prevenda', p_id, 'venda', v_venda,
    'loja', public._lin_loja(r.loja_id), 'pendencia', r.pendencia));
  return v_venda;
end $$;

create or replace function public.lin_prevenda_descartar(p_id bigint, p_motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare r public.lin_prevendas; v_m text := trim(coalesce(p_motivo, ''));
begin
  if not public.lin_vende() then raise exception 'Seu login não tem acesso ao Sistema Linum. Fale com a Nervia.'; end if;
  select * into r from public.lin_prevendas where id = p_id for update;
  perform public._lin_prevenda_pode(r);
  if length(v_m) < 3 then raise exception 'Escreva o motivo do descarte (ex.: a cliente desistiu)'; end if;
  update public.lin_prevendas set situacao = 'descartada', motivo = left(v_m, 300),
         encerrado_por = auth.uid(), encerrado_nome = public._lin_nome(), encerrado_em = now()
   where id = p_id;
  perform public._lin_auditar('linum_prevenda_descartada', null, jsonb_build_object('prevenda', p_id, 'loja', public._lin_loja(r.loja_id),
    'cliente', (select nome from public.lin_clientes where id = r.cliente_id), 'motivo', v_m, 'pecas', public._lin_prevenda_resumo(r.dados)));
end $$;

revoke execute on function public.lin_prevenda_salvar(jsonb) from public, anon;
revoke execute on function public.lin_prevenda_vender(bigint, jsonb) from public, anon;
revoke execute on function public.lin_prevenda_descartar(bigint, text) from public, anon;
grant execute on function public.lin_prevenda_salvar(jsonb) to authenticated;
grant execute on function public.lin_prevenda_vender(bigint, jsonb) to authenticated;
grant execute on function public.lin_prevenda_descartar(bigint, text) to authenticated;
