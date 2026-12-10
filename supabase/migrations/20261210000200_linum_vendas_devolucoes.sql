-- Linum 2.85 (pedido do Marco em 10/12/2026): a lista de vendas mostra quando peças da venda
-- foram devolvidas numa troca. Mesma regra de leitura da lin_vendas_com_nf (2.78): o Dono vê
-- todas; quem vende, as próprias vendas — mesmo que a troca tenha sido feita por outra pessoa.
-- Só leitura; nenhum dado muda.
create or replace function public.lin_vendas_devolucoes(p_vendas bigint[])
returns table(venda_id bigint, troca_id bigint, data date, variante_id uuid, referencia text, descricao text, cor text, tamanho text, quantidade integer)
language sql stable security definer set search_path = public as $$
  select t.venda_id, t.id, t.data, ti.variante_id, ti.referencia, ti.descricao, ti.cor, ti.tamanho, ti.quantidade
    from public.lin_trocas t
    join public.lin_troca_itens ti on ti.troca_id = t.id and ti.tipo = 'devolvida'
    join public.lin_vendas v on v.id = t.venda_id
   where t.cancelada_em is null and t.venda_id = any(coalesce(p_vendas, '{}'))
     and (public.lin_eh_dono() or (public.lin_vende() and v.vendedora_id = auth.uid()))
   order by t.venda_id, t.id, ti.id;
$$;
revoke execute on function public.lin_vendas_devolucoes(bigint[]) from public, anon;
grant execute on function public.lin_vendas_devolucoes(bigint[]) to authenticated;
