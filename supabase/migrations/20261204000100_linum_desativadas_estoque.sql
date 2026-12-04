-- Sistema Linum 2.81 (pedido do Marco em 04/12/2026, depois da importação do levantamento da Gávea de 02/11):
-- cor/tamanho (ou peça) DESATIVADO com peça no estoque não conta no Estoque (a tela já não mostrava), mas a equipe
-- precisa saber que existe para dar saída (com motivo) ou reativar. Esta função só LÊ: lista as peças paradas
-- em variação ou produto desativado. A saída continua pela lin_movimentar (aceita variação desativada; auditada).
create or replace function public.lin_desativadas_estoque() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque vê as peças desativadas'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'variante_id', v.id, 'produto_id', p.id, 'referencia', p.referencia, 'descricao', p.descricao,
      'cor', v.cor, 'tamanho', v.tamanho, 'edicao', coalesce(v.edicao, ''), 'loja_id', e.loja_id,
      'quantidade', e.quantidade, 'variante_ativa', v.ativo, 'produto_ativo', p.ativo)
      order by p.descricao, p.referencia, v.cor, v.tamanho, e.loja_id)
    from public.lin_estoque e
    join public.lin_variantes v on v.id = e.variante_id
    join public.lin_produtos p on p.id = v.produto_id
   where e.quantidade <> 0 and not (v.ativo and p.ativo)), '[]');
end $$;
revoke execute on function public.lin_desativadas_estoque() from public, anon;
grant execute on function public.lin_desativadas_estoque() to authenticated;
