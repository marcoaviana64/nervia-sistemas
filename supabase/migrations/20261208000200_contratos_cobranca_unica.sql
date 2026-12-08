-- Contratos 2.2 (pedido do Marco em 08/12/2026): "Criar cobranças" não repete mês já cobrado
-- em OUTRO contrato do mesmo cliente. Em 04/12/2026 a data de início de dois contratos
-- renovados foi trocada para 01/01/2026 e o botão criou de novo os meses de 01 a 10, que já
-- estavam no contrato anterior (24 cobranças duplicadas, excluídas à mão em 05/12).
-- Só muda a condição de "já existe"; o resto é igual à versão 2.0. Cobrança avulsa (sem
-- contrato) não conta. Os meses pulados ficam no histórico do contrato e na auditoria.
create or replace function public.ctr_cobrancas_gerar(p_contrato bigint, p_ate date default null) returns int
language plpgsql security definer set search_path = public as $$
declare k public.ctr_contratos; v_fim date; m date; v_n int := 0; v_meses int; v_comp text; v_venc date; v_pul text[] := '{}';
begin
  select * into k from public.ctr_contratos where id = p_contrato for update;
  if not found then raise exception 'Contrato não encontrado.'; end if;
  perform public._ctr_gestor(k.empresa_id);
  if k.situacao = 'rascunho' then raise exception 'Gere o contrato (Word) antes de criar as cobranças.'; end if;
  v_fim := coalesce(p_ate, k.fim, make_date(extract(year from public._ctr_hoje())::int, 12, 31));
  v_fim := least(v_fim, coalesce(k.fim, v_fim), coalesce(k.encerrado_em, v_fim));
  m := date_trunc('month', k.inicio)::date;
  while m <= v_fim loop
    v_comp := to_char(m, 'YYYY/MM');
    v_venc := make_date(extract(year from m)::int, extract(month from m)::int,
                        least(k.dia_vencimento, extract(day from (m + interval '1 month - 1 day'))::int));
    if exists (select 1 from public.ctr_cobrancas where cliente_id = k.cliente_id and empresa_id = k.empresa_id and contrato_id is not null and contrato_id <> k.id and competencia = v_comp) then
      v_pul := v_pul || v_comp;
    elsif not exists (select 1 from public.ctr_cobrancas where contrato_id = k.id and competencia = v_comp) then
      insert into public.ctr_cobrancas (empresa_id, cliente_id, contrato_id, competencia, vencimento, valor) values (k.empresa_id, k.cliente_id, k.id, v_comp, v_venc, k.valor_mensal);
      v_n := v_n + 1;
    end if;
    if extract(month from m) = 12 and k.parcela_extra then
      v_comp := to_char(m, 'YYYY') || '/13';
      v_meses := 12 - extract(month from greatest(k.inicio, make_date(extract(year from m)::int, 1, 1)))::int + 1;
      if exists (select 1 from public.ctr_cobrancas where cliente_id = k.cliente_id and empresa_id = k.empresa_id and contrato_id is not null and contrato_id <> k.id and competencia = v_comp) then
        v_pul := v_pul || v_comp;
      elsif not exists (select 1 from public.ctr_cobrancas where contrato_id = k.id and competencia = v_comp) then
        insert into public.ctr_cobrancas (empresa_id, cliente_id, contrato_id, competencia, vencimento, valor, descricao)
        values (k.empresa_id, k.cliente_id, k.id, v_comp, v_venc, round(k.valor_mensal * v_meses / 12, 2),
                case when v_meses < 12 then format('Parcela extra proporcional (%s/12)', v_meses) else 'Parcela extra de dezembro' end);
        v_n := v_n + 1;
      end if;
    end if;
    m := (m + interval '1 month')::date;
  end loop;
  if v_n > 0 or cardinality(v_pul) > 0 then
    perform public._ctr_evento(k.id, format('%s cobrança(s) criada(s)', v_n),
      'até ' || to_char(v_fim, 'MM/YYYY') || case when cardinality(v_pul) > 0
        then '; já cobrados em outro contrato do cliente (não repetidos): ' || array_to_string(v_pul, ', ') else '' end);
    perform public._ctr_auditar('contratos_cobrancas_geradas', jsonb_build_object('contrato', public._ctr_contrato_nome(k.id), 'contrato_id', k.id,
      'quantidade', v_n, 'ate', v_fim, 'puladas_outro_contrato', to_jsonb(v_pul)), k.empresa_id);
  end if;
  return v_n;
end $$;
