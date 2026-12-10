-- Sistema Linum 3.1 — perfil da cliente na ficha (pedido do Marco em 10/12/2026: "em clientes ter uma ficha dele, informando
-- compras, quais peças, tamanhos que geralmente compra, cores que geralmente gosta, quanto tempo leva para comprar, se tem
-- alguma informação, estatísticas e mais coisas para a vendedora ler sobre o cliente").
-- A vendedora só lê as PRÓPRIAS vendas (RLS de lin_vendas); para o perfil ela precisa de todas as compras da cliente.
-- Esta função devolve, para quem vende (lin_vende()), as compras da cliente SEM valores (como o histórico do CRM, que já
-- mostra as peças sem valor para toda a equipe); valor pago e formas de pagamento só para o Dono. Também: peças
-- devolvidas em troca, malinhas/reservas, ajustes e visitas do fluxo ligadas à cliente. Só cria uma função; não grava nada.
create or replace function public.lin_cliente_perfil(p_cliente uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare d boolean := public.lin_eh_dono();
begin
  if not public.lin_vende() then raise exception 'Sem acesso ao Sistema Linum'; end if;
  if not exists (select 1 from public.lin_clientes where id = p_cliente) then raise exception 'Cliente não encontrada'; end if;
  return jsonb_build_object(
    'compras', coalesce((select jsonb_agg(jsonb_build_object(
        'id', v.id, 'data', v.data, 'em', v.criado_em, 'loja', l.nome, 'vendedora', v.vendedora_nome,
        'valor', case when d then v.valor_total - coalesce(v.credito_usado, 0) end,
        'formas', case when d then (select jsonb_agg(distinct pg ->> 'forma') from jsonb_array_elements(coalesce(v.pagamentos, '[]')) pg) end,
        'itens', (select coalesce(jsonb_agg(jsonb_build_object('referencia', i.referencia, 'descricao', i.descricao, 'cor', i.cor, 'tamanho', i.tamanho,
                    'edicao', i.edicao, 'quantidade', i.quantidade, 'produto', va.produto_id, 'categoria', p.categoria, 'tecido', p.tecido,
                    'tipo', c.tipo_peca, 'promocao', i.promocao_id is not null or coalesce(i.desconto_pct, 0) > 0) order by i.id), '[]')
                  from public.lin_venda_itens i left join public.lin_variantes va on va.id = i.variante_id
                  left join public.lin_produtos p on p.id = va.produto_id left join public.lin_classificacoes c on c.id = p.classificacao_id
                  where i.venda_id = v.id)) order by v.data desc, v.id desc)
      from public.lin_vendas v left join public.lin_lojas l on l.id = v.loja_id
      where v.cliente_id = p_cliente and v.cancelada_em is null), '[]'),
    'devolvidas', coalesce((select jsonb_agg(jsonb_build_object('data', t.data, 'referencia', i.referencia, 'descricao', i.descricao,
        'cor', i.cor, 'tamanho', i.tamanho, 'quantidade', i.quantidade) order by t.data desc)
      from public.lin_trocas t join public.lin_troca_itens i on i.troca_id = t.id and i.tipo = 'devolvida'
      where t.cliente_id = p_cliente and t.cancelada_em is null), '[]'),
    'malinhas', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'tipo', c.tipo, 'em', c.criado_em, 'situacao', c.situacao,
        'levadas', (select coalesce(sum(quantidade), 0) from public.lin_cond_itens where condicional_id = c.id),
        'compradas', (select coalesce(sum(compradas), 0) from public.lin_cond_itens where condicional_id = c.id),
        'devolvidas', (select coalesce(sum(devolvidas), 0) from public.lin_cond_itens where condicional_id = c.id)) order by c.criado_em desc)
      from public.lin_condicionais c where c.cliente_id = p_cliente), '[]'),
    'ajustes', coalesce((select jsonb_agg(jsonb_build_object('servico', a.servico, 'peca', a.peca, 'em', a.enviado_em, 'situacao', a.situacao) order by a.enviado_em desc)
      from public.lin_ajustes a where a.cliente_id = p_cliente and a.situacao <> 'cancelado'), '[]'),
    'visitas', coalesce((select jsonb_agg(jsonb_build_object('data', x.data, 'loja', l.nome, 'pecas', x.pecas, 'gostou', x.gostou, 'observacao', x.observacao) order by x.data desc)
      from public.lin_visitas x left join public.lin_lojas l on l.id = x.loja_id where x.cliente_id = p_cliente), '[]'),
    'dono', d);
end $$;
revoke execute on function public.lin_cliente_perfil(uuid) from public, anon;
grant execute on function public.lin_cliente_perfil(uuid) to authenticated;
