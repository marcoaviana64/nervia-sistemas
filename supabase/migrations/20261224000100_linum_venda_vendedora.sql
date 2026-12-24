-- Sistema Linum 3.27: trocar a vendedora de uma venda (pedido do Marco em 23/12/2026: a venda nº 108 foi lançada
-- no login dele e quem vendeu foi a Silvana; "botão trocar vendedor somente para admin e Gorette").
--   * A venda continua imutável; a exceção é a vendedora (e a comissão recalculada), só pela lin_venda_vendedora
--     (marca lin.corrigir_vendedora na transação, que o gatilho lin_vendas_imutavel aceita só para essas 4 colunas).
--   * Só o Dono (a Gorette) e a equipe Nervia (lin_eh_dono), venda não cancelada, motivo com pelo menos 5 letras.
--   * A nova vendedora tem de estar na equipe do Linum com o app liberado (como a lista lin_vendedoras) ou ser da
--     equipe Nervia. A comissão é recalculada pela regra dela na loja e na data da venda (_lin_comissao_pct), sobre
--     valor_total − crédito usado, igual ao registro da venda.
--   * Não mexe em peças, valores, pagamentos, estoque nem no histórico do CRM.
--   * Auditoria linum_venda_vendedora_trocada (vendedora e comissão antes/depois, motivo).

create or replace function public.lin_vendas_imutavel() returns trigger
language plpgsql as $$
declare v_livres text[] := array['cancelada_em', 'cancelada_por', 'cancelada_nome', 'motivo_cancelamento', 'valor_nf'];
begin
  if tg_op = 'DELETE' then raise exception 'Venda ou troca não se apaga: cancele com motivo'; end if;
  if tg_table_name = 'lin_venda_itens' and current_setting('lin.marcar_promo', true) = 'sim'
     and (to_jsonb(new) - array['promocao_id', 'promocao_nome', 'promocao_desconto_geral'])
         = (to_jsonb(old) - array['promocao_id', 'promocao_nome', 'promocao_desconto_geral']) then
    return new;                                              -- só pela _lin_venda_marcar_promo
  end if;
  if tg_table_name in ('lin_venda_itens', 'lin_troca_itens') then raise exception 'Os itens não podem ser alterados'; end if;
  if old.criado_em = now() then return new; end if;   -- a própria função de registro fecha os totais na mesma transação
  if tg_table_name = 'lin_vendas' and current_setting('lin.corrigir_data', true) = 'sim' then
    v_livres := v_livres || 'data'::text;                   -- só pela lin_venda_corrigir_data
  end if;
  if tg_table_name = 'lin_vendas' and current_setting('lin.corrigir_cliente', true) = 'sim' then
    v_livres := v_livres || 'cliente_id'::text;             -- só pela lin_venda_cliente
  end if;
  if tg_table_name = 'lin_vendas' and current_setting('lin.corrigir_cv', true) = 'sim'
     and public._lin_pag_sem_cv(to_jsonb(new) -> 'pagamentos') = public._lin_pag_sem_cv(to_jsonb(old) -> 'pagamentos') then
    v_livres := v_livres || 'pagamentos'::text;             -- só pela lin_venda_comprovante, e só o CV
  end if;
  if tg_table_name = 'lin_vendas' and current_setting('lin.corrigir_comissao', true) = 'sim' then
    v_livres := v_livres || array['comissao_pct', 'comissao_valor'];   -- só pelo recálculo das regras de comissão
  end if;
  if tg_table_name = 'lin_vendas' and current_setting('lin.corrigir_vendedora', true) = 'sim' then
    v_livres := v_livres || array['vendedora_id', 'vendedora_nome', 'comissao_pct', 'comissao_valor'];   -- só pela lin_venda_vendedora
  end if;
  if (to_jsonb(new) - v_livres) is distinct from (to_jsonb(old) - v_livres) then
    raise exception 'Não pode ser alterada: cancele com motivo e registre de novo';
  end if;
  return new;
end $$;

create or replace function public.lin_venda_vendedora(p_venda bigint, p_vendedora uuid, p_motivo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v public.lin_vendas; v_motivo text := btrim(coalesce(p_motivo, '')); v_nome text; v_pct numeric; v_val numeric;
begin
  if not public.lin_eh_dono() then raise exception 'Somente a Dona (ou a equipe Nervia) troca a vendedora da venda'; end if;
  select * into v from public.lin_vendas where id = p_venda for update;
  if not found then raise exception 'Venda não encontrada'; end if;
  if v.cancelada_em is not null then raise exception 'A venda nº % está cancelada', v.id; end if;
  if p_vendedora is null then raise exception 'Escolha quem vendeu'; end if;
  if p_vendedora = v.vendedora_id then raise exception 'A venda já está no nome de %', v.vendedora_nome; end if;
  if length(v_motivo) < 5 then raise exception 'Escreva o motivo da troca (pelo menos 5 letras)'; end if;
  select coalesce(nullif(trim(p.nome), ''), p.email) into v_nome from public.perfis p
   where p.user_id = p_vendedora
     and (coalesce(p.admin, false)
          or (exists (select 1 from public.lin_membros m where m.user_id = p_vendedora)
              and exists (select 1 from public.app_acessos a where a.user_id = p_vendedora and a.app_id = 'linum')));
  if v_nome is null then raise exception 'Essa pessoa não está na equipe do Linum'; end if;
  v_pct := coalesce(public._lin_comissao_pct(p_vendedora, v.loja_id, v.data), 0);
  v_val := round((v.valor_total - coalesce(v.credito_usado, 0)) * v_pct / 100, 2);
  perform set_config('lin.corrigir_vendedora', 'sim', true);
  update public.lin_vendas set vendedora_id = p_vendedora, vendedora_nome = v_nome, comissao_pct = v_pct, comissao_valor = v_val
   where id = p_venda;
  perform set_config('lin.corrigir_vendedora', '', true);
  perform public._lin_auditar('linum_venda_vendedora_trocada', null, jsonb_build_object('venda_id', v.id, 'loja', public._lin_loja(v.loja_id),
    'data', v.data, 'valor_total', v.valor_total, 'motivo', v_motivo,
    'antes', jsonb_build_object('vendedora', v.vendedora_nome, 'comissao_pct', coalesce(v.comissao_pct, 0), 'comissao_valor', coalesce(v.comissao_valor, 0)),
    'depois', jsonb_build_object('vendedora', v_nome, 'comissao_pct', v_pct, 'comissao_valor', v_val)));
  return jsonb_build_object('vendedora', v_nome, 'comissao_pct', v_pct, 'comissao_valor', v_val);
end $$;
revoke execute on function public.lin_venda_vendedora(bigint, uuid, text) from public, anon;
grant execute on function public.lin_venda_vendedora(bigint, uuid, text) to authenticated;
