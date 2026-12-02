-- Sistema Linum 2.79 — troca de peça que a pessoa GANHOU DE PRESENTE e transferência de crédito entre clientes (pedido do Marco
-- em 02/12/2026: na troca T1 a Silvana registrou a devolução de um presente e o crédito ficou com quem comprou; "neste caso de ser
-- um presente o crédito deve ficar com a nova cliente fazendo um cadastro" — é também uma oportunidade de captar a cliente).
--   * lin_troca_presente(troca): depois da troca registrada com a cliente = quem TROUXE a peça (não quem comprou), marca-a no
--     CRM: origem "Ganhou de presente" (se vazia), possível cliente (se ainda não comprou), contato "veio à loja" com a troca e
--     as peças, próximo contato em 7 dias. Quem registrou a troca ou o Dono. Idempotente. Auditoria linum_troca_presente.
--   * lin_creditos.tipo ganha 'transferencia' (− de uma cliente, + na outra, mesma operação); lin_credito_transferir(de, para,
--     valor, motivo): só o Dono, até o saldo de quem cede, motivo ≥ 5; auditoria linum_credito_transferido.
--   * o índice "um por operação" passa a ignorar também as transferências (como já ignorava os ajustes).
-- Só acrescenta um tipo, recria um índice com a mesma regra e cria duas funções; nenhum lançamento existente muda.

alter table public.lin_creditos drop constraint if exists lin_creditos_tipo_check;
alter table public.lin_creditos add constraint lin_creditos_tipo_check
  check (tipo in ('devolucao', 'venda', 'venda_cancelada', 'devolucao_cancelada', 'ajuste', 'transferencia'));
drop index if exists public.lin_creditos_um_por_operacao;
create unique index if not exists lin_creditos_um_por_operacao on public.lin_creditos (tipo, coalesce(troca_id, 0), coalesce(venda_id, 0))
  where tipo not in ('ajuste', 'transferencia');

create or replace function public.lin_credito_transferir(p_de uuid, p_para uuid, p_valor numeric, p_motivo text) returns numeric
language plpgsql security definer set search_path = public as $$
declare v_de text; v_para text; v_saldo numeric; v_val numeric := round(coalesce(p_valor, 0), 2); v_mot text := trim(coalesce(p_motivo, ''));
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono transfere crédito entre clientes'; end if;
  if p_de is null or p_para is null or p_de = p_para then raise exception 'Escolha a cliente que recebe o crédito (outra pessoa)'; end if;
  -- trava as duas, sempre na mesma ordem
  perform 1 from public.lin_clientes where id in (p_de, p_para) order by id for update;
  select nome into v_de from public.lin_clientes where id = p_de;
  select nome into v_para from public.lin_clientes where id = p_para;
  if v_de is null or v_para is null then raise exception 'Cliente não encontrado'; end if;
  if v_val <= 0 then raise exception 'Informe o valor a transferir'; end if;
  if length(v_mot) < 5 then raise exception 'Informe o motivo da transferência'; end if;
  v_saldo := public.lin_cliente_saldo(p_de);
  if v_val > v_saldo then raise exception '% tem só R$ % de crédito', v_de, replace(to_char(v_saldo, 'FM9999990.00'), '.', ','); end if;
  insert into public.lin_creditos (cliente_id, tipo, valor, observacao, criado_por, criado_nome) values
    (p_de, 'transferencia', -v_val, 'Transferido para ' || v_para || ': ' || v_mot, auth.uid(), public._lin_nome()),
    (p_para, 'transferencia', v_val, 'Recebido de ' || v_de || ': ' || v_mot, auth.uid(), public._lin_nome());
  perform public._lin_auditar('linum_credito_transferido', null, jsonb_build_object('de', v_de, 'de_id', p_de, 'para', v_para, 'para_id', p_para,
    'valor', v_val, 'motivo', v_mot, 'saldo_de', v_saldo - v_val, 'saldo_para', public.lin_cliente_saldo(p_para)));
  return public.lin_cliente_saldo(p_para);
end $$;
revoke execute on function public.lin_credito_transferir(uuid, uuid, numeric, text) from public, anon;
grant execute on function public.lin_credito_transferir(uuid, uuid, numeric, text) to authenticated;

create or replace function public.lin_troca_presente(p_troca bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.lin_trocas; v_comprador uuid; v_nome text; v_pecas text; v_loja text;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date; v_txt text;
begin
  if not public.lin_vende() then raise exception 'Seu login não tem acesso ao Sistema Linum. Fale com a Nervia.'; end if;
  select * into t from public.lin_trocas where id = p_troca;
  if t.id is null then raise exception 'Troca não encontrada'; end if;
  if not (public.lin_eh_dono() or t.atendente_id = auth.uid() or t.criado_por = auth.uid()) then
    raise exception 'Só quem registrou a troca (ou o Dono) marca o presente';
  end if;
  if t.cancelada_em is not null then raise exception 'Troca cancelada'; end if;
  if t.cliente_id is null then raise exception 'Informe quem trouxe a peça (a cliente da troca)'; end if;
  if t.venda_id is not null then
    select cliente_id into v_comprador from public.lin_vendas where id = t.venda_id;
    if v_comprador = t.cliente_id then raise exception 'Num presente, a cliente da troca é quem trouxe a peça, não quem comprou'; end if;
  end if;
  v_txt := '(troca T' || t.id || ')';
  if exists (select 1 from public.lin_contatos where cliente_id = t.cliente_id and texto like '%' || v_txt || '%') then return; end if;
  select nome into v_nome from public.lin_clientes where id = t.cliente_id for update;
  select nome into v_loja from public.lin_lojas where id = t.loja_id;
  select string_agg(trim(concat_ws(' ', i.referencia, i.descricao, nullif(i.cor, ''), nullif(i.tamanho, ''))), ', ' order by i.id) into v_pecas
    from public.lin_troca_itens i where i.troca_id = t.id and i.tipo = 'devolvida';
  update public.lin_clientes set origem = 'Ganhou de presente' where id = t.cliente_id and coalesce(trim(origem), '') = '';
  update public.lin_clientes set situacao = 'possivel' where id = t.cliente_id and situacao = 'cliente'
    and not exists (select 1 from public.lin_vendas v where v.cliente_id = t.cliente_id and v.cancelada_em is null);
  insert into public.lin_contatos (cliente_id, por, por_nome, canal, resultado, texto, proximo_contato)
  values (t.cliente_id, auth.uid(), public._lin_nome(), 'loja', 'veio_a_loja',
          'Veio trocar uma peça que ganhou de presente ' || v_txt || coalesce(' na loja ' || v_loja, '') || coalesce(': ' || v_pecas, '') ||
          '. O crédito da troca ficou na conta dela.', v_hoje + 7);
  update public.lin_clientes set ultimo_contato = now(),
    proximo_contato = case when proximo_contato is null or proximo_contato < v_hoje or proximo_contato > v_hoje + 7 then v_hoje + 7 else proximo_contato end
  where id = t.cliente_id;
  perform public._lin_auditar('linum_troca_presente', null, jsonb_build_object('troca', t.id, 'cliente_id', t.cliente_id, 'cliente', v_nome,
    'venda', t.venda_id, 'pecas', v_pecas));
end $$;
revoke execute on function public.lin_troca_presente(bigint) from public, anon;
grant execute on function public.lin_troca_presente(bigint) to authenticated;
