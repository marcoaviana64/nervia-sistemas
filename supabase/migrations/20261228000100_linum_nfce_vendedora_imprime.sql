-- Linum 3.33 (pedido do Marco em 28/12/2026): a vendedora reimprime a nota fiscal (DANFE NFC-e) das PRÓPRIAS vendas.
-- Só leitura das notas autorizadas/canceladas da venda; emitir, cancelar e inutilizar continuam só do Dono.
-- A tabela lin_nfce continua lida só por Dono/Estoque; aqui sai só o necessário para imprimir (sem observação interna).
create or replace function public.lin_nfce_da_venda(p_venda bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v public.lin_vendas;
begin
  select * into v from public.lin_vendas where id = p_venda;
  if v.id is null then raise exception 'Venda nº % não encontrada', p_venda; end if;
  if not (public.lin_eh_dono() or public.lin_controla_estoque()
          or (public.lin_vende() and (v.vendedora_id = auth.uid() or v.criado_por = auth.uid()))) then
    raise exception 'Você só imprime a nota fiscal das suas vendas';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'venda_id', n.venda_id, 'numero', n.numero, 'serie', n.serie, 'ambiente', n.ambiente,
                     'situacao', n.situacao, 'chave', n.chave, 'xml', n.xml) order by n.id desc)
                   from public.lin_nfce n where n.venda_id = v.id and n.situacao in ('autorizada', 'cancelada')), '[]'::jsonb);
end $$;
revoke execute on function public.lin_nfce_da_venda(bigint) from public, anon;
grant execute on function public.lin_nfce_da_venda(bigint) to authenticated;
