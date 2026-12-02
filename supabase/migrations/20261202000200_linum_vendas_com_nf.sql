-- Sistema Linum 2.78 — etiqueta "NF" na lista de vendas para TODA a equipe (pedido do Marco em 02/12/2026: "todos podem ver
-- que uma NF foi emitida para aquela venda"). As notas (lin_nfce) continuam legíveis só pelo Dono; esta função devolve apenas
-- QUAIS vendas têm NFC-e autorizada (e o ambiente), e só das vendas que a pessoa já pode ver (mesma regra da lin_vendas_ler:
-- Dono todas; quem vende, as próprias). Sem número, chave, valores ou XML da nota. Só cria uma função.
create or replace function public.lin_vendas_com_nf(p_vendas bigint[]) returns table (venda_id bigint, ambiente smallint)
language sql stable security definer set search_path = public as $$
  select distinct n.venda_id, n.ambiente
  from public.lin_nfce n
  join public.lin_vendas v on v.id = n.venda_id
  where n.situacao = 'autorizada' and n.venda_id = any(coalesce(p_vendas, '{}'))
    and (public.lin_eh_dono() or (public.lin_vende() and v.vendedora_id = auth.uid()));
$$;
revoke execute on function public.lin_vendas_com_nf(bigint[]) from public, anon;
grant execute on function public.lin_vendas_com_nf(bigint[]) to authenticated;
