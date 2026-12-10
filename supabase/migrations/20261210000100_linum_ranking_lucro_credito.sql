-- Linum 2.84 (pedido do Marco em 10/12/2026, depois da 2.83):
-- 1) Ranking: o valor vendido de cada pessoa conta só o que a cliente pagou de novo
--    (valor_total − credito_usado); o crédito de troca/devolução já contou na venda original.
-- 2) Lucro: peça devolvida numa troca (lin_troca_itens tipo 'devolvida', troca não cancelada,
--    ligada à venda) sai da venda original — quantidade, tabela, vendido e custo proporcionais.
--    A peça nova é uma venda normal (com o crédito), que já entra inteira.
-- Só troca as duas funções de leitura; nenhum dado muda.

create or replace function public.lin_ranking(p_de date, p_ate date)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare v_dono boolean := public.lin_eh_dono(); v_eu uuid := auth.uid(); v jsonb;
begin
  if not public.lin_vende() then raise exception 'Seu login não tem acesso ao Sistema Linum. Fale com a Nervia.'; end if;
  if p_de is null or p_ate is null or p_ate < p_de or p_ate - p_de > 370 then raise exception 'Período inválido'; end if;
  with gente as (
    select m.user_id, coalesce(nullif(trim(pf.nome), ''), pf.email) as nome
      from public.lin_membros m join public.perfis pf on pf.user_id = m.user_id
     where m.papel <> 'dono' and exists (select 1 from public.app_acessos a where a.user_id = m.user_id and a.app_id = 'linum')
  ), vendas as (
    -- 2.84: sem o crédito da cliente (já contado na venda original)
    select vendedora_id as user_id, sum(valor_total - coalesce(credito_usado, 0)) as valor, count(*) as n, count(cliente_id) as com_cliente
      from public.lin_vendas where cancelada_em is null and data between p_de and p_ate group by vendedora_id
  ), registros as (
    select user_id, count(*) as n from (
      select por as user_id from public.lin_contatos where venda_id is null and (em at time zone 'America/Sao_Paulo')::date between p_de and p_ate
      union all select por from public.lin_visitas where data between p_de and p_ate
      union all select criado_por from public.lin_clientes where (criado_em at time zone 'America/Sao_Paulo')::date between p_de and p_ate
    ) x group by user_id
  ), base as (
    select g.user_id, g.nome, coalesce(v.valor, 0) as valor, coalesce(v.n, 0) as n_vendas, coalesce(v.com_cliente, 0) as com_cliente,
           coalesce(r.n, 0) as registros
      from gente g left join vendas v using (user_id) left join registros r using (user_id)
  ), crit as (
    select b.*,
      case when b.n_vendas > 0 and max(b.valor) over () > 0 then 1 + 4 * b.valor / max(b.valor) over () end as c_vendas,
      case when b.n_vendas > 0 then 1 + 4 * b.com_cliente::numeric / b.n_vendas end as c_clientes,
      case when max(b.registros) over () > 0 and (b.registros > 0 or b.n_vendas > 0) then 1 + 4 * b.registros::numeric / max(b.registros) over () end as c_crm
    from base b
  ), fim as (
    select c.*, (select avg(x) from unnest(array[c.c_vendas, c.c_clientes, c.c_crm]) x) as final,
           (select count(x) from unnest(array[c.c_vendas, c.c_clientes, c.c_crm]) x) as criterios
      from crit c
  ), pos as (
    select f.*, case when f.final is not null then rank() over (order by round(f.final, 1) desc nulls last) end as posicao from fim f
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', f.user_id, 'nome', f.nome, 'eu', f.user_id = v_eu,
      'posicao', f.posicao,
      'final', round(f.final, 1), 'criterios', f.criterios,
      'vendas', round(f.c_vendas, 1), 'clientes', round(f.c_clientes, 1), 'crm', round(f.c_crm, 1),
      -- números e comentário: só o Dono e a própria pessoa
      'valor', case when v_dono or f.user_id = v_eu then f.valor end,
      'n_vendas', case when v_dono or f.user_id = v_eu then f.n_vendas end,
      'com_cliente', case when v_dono or f.user_id = v_eu then f.com_cliente end,
      'registros', case when v_dono or f.user_id = v_eu then f.registros end
    ) order by f.posicao nulls last, f.nome), '[]') into v
  from pos f;
  return jsonb_build_object('dono', v_dono, 'participantes', v);
end $function$;

create or replace function public.lin_lucro_itens(p_de date, p_ate date)
 returns table(venda_id bigint, data date, loja_id uuid, vendedora_id uuid, vendedora_nome text, produto_id uuid, variante_id uuid, referencia text, descricao text, cor text, tamanho text, edicao text, quantidade integer, tabela numeric, vendido numeric, custo_unitario numeric, custo numeric)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono vê o lucro das vendas'; end if;
  if p_de is null or p_ate is null or p_ate < p_de then raise exception 'Informe o período'; end if;
  if p_ate - p_de > 800 then raise exception 'Período de no máximo 2 anos'; end if;
  return query
  with dev as (   -- 2.84: peças devolvidas por venda × variação (trocas não canceladas)
    select t.venda_id, ti.variante_id, sum(ti.quantidade)::int q
      from public.lin_trocas t join public.lin_troca_itens ti on ti.troca_id = t.id
     where t.cancelada_em is null and t.venda_id is not null and ti.tipo = 'devolvida' and ti.variante_id is not null
     group by t.venda_id, ti.variante_id
  ), base as (
    select i.id item_id, v.id venda_id, v.data, v.loja_id, v.vendedora_id, v.vendedora_nome, va.produto_id, i.variante_id, i.referencia, i.descricao,
           i.cor, i.tamanho, i.edicao, i.quantidade q0,
           -- a devolução tira primeiro das primeiras linhas da mesma variação na venda
           greatest(0, least(i.quantidade, coalesce(d.q, 0) - coalesce(sum(i.quantidade) over (partition by v.id, i.variante_id order by i.id
                     rows between unbounded preceding and 1 preceding), 0)))::int dq,
           round(i.preco_tabela * i.quantidade, 2) tabela0,
           round(i.valor_total - case when coalesce(v.valor_itens, 0) > 0 then coalesce(v.desconto, 0) * i.valor_total / v.valor_itens else 0 end, 2) vendido0,
           case when va.id is not null then coalesce(public._lin_custo_em(va.produto_id, va.id, v.criado_em), va.preco_custo, pr.preco_custo) end cu
      from public.lin_vendas v
      join public.lin_venda_itens i on i.venda_id = v.id
      left join public.lin_variantes va on va.id = i.variante_id
      left join public.lin_produtos pr on pr.id = va.produto_id
      left join dev d on d.venda_id = v.id and d.variante_id = i.variante_id
     where v.cancelada_em is null and v.data between p_de and p_ate
  )
  select x.venda_id, x.data, x.loja_id, x.vendedora_id, x.vendedora_nome, x.produto_id, x.variante_id, x.referencia, x.descricao,
         x.cor, x.tamanho, x.edicao, (x.q0 - x.dq)::int,
         round(x.tabela0 * (x.q0 - x.dq) / x.q0, 2), round(x.vendido0 * (x.q0 - x.dq) / x.q0, 2),
         x.cu, round(x.cu * (x.q0 - x.dq), 2)
    from base x
   where x.q0 > x.dq
   order by x.data, x.venda_id, x.item_id;   -- ordem fixa: a tela lê em páginas de 1000
end $function$;
