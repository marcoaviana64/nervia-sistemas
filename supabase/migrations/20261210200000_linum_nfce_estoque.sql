-- Sistema Linum 2.98 (pedido do Marco em 10/12/2026): quem é do Estoque EMITE a NFC-e (na térmica ou em página),
-- de qualquer venda, e vê todas as notas na aba Notas fiscais. Só emissão: cancelar, inutilizar número,
-- observação interna e Configurar NFC-e continuam só do Dono/admin.

-- 1) leitura das notas e da configuração (sem os próximos números) para Dono e Estoque
drop policy if exists lin_nfce_ler on public.lin_nfce;
create policy lin_nfce_ler on public.lin_nfce for select to authenticated
  using ((select public.lin_eh_dono()) or (select public.lin_controla_estoque()));
drop policy if exists lin_nfce_config_ler on public.lin_nfce_config;
create policy lin_nfce_config_ler on public.lin_nfce_config for select to authenticated
  using ((select public.lin_eh_dono()) or (select public.lin_controla_estoque()));

-- 2) emissão: _lin_nfce_preparar igual à 2.95, só a permissão muda (troca de uma linha conferida)
do $$
declare d text := pg_get_functiondef('public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint)'::regprocedure);
        velho text := $t$if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono emite a nota fiscal (fase de testes)'; end if;$t$;
        novo  text := $t$if p_user is null or not (public.lin_eh_dono() or public.lin_controla_estoque()) then raise exception 'Somente o Dono ou o Estoque emitem a nota fiscal'; end if;$t$;
begin
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception '_lin_nfce_preparar não tem exatamente uma linha de permissão esperada: migração interrompida';
  end if;
  execute replace(d, velho, novo);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint) from public, anon, authenticated;

-- 3) leitura de uma nota pela função: Dono e Estoque; devolve "dono" para a função recusar cancelar/inutilizar ao Estoque
create or replace function public._lin_nfce_ler(p_user uuid, p_id bigint, p_emitente smallint default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.lin_nfce; c public.lin_nfce_config; eh_dono boolean;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  eh_dono := p_user is not null and public.lin_eh_dono();
  if p_user is null or not (eh_dono or public.lin_controla_estoque()) then raise exception 'Somente o Dono ou o Estoque mexem na nota fiscal'; end if;
  if p_id is not null then
    select * into r from public.lin_nfce where id = p_id;
    if r.id is null then raise exception 'Nota não encontrada'; end if;
  end if;
  select * into c from public.lin_nfce_config where id = coalesce(r.emitente, p_emitente, 1);
  if c.id is null then raise exception 'Emitente não encontrado'; end if;
  return jsonb_build_object('nfce', case when r.id is null then null else to_jsonb(r) - 'xml' - 'cancel_xml' end,
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao', 'dono', eh_dono);
end $$;
revoke execute on function public._lin_nfce_ler(uuid, bigint, smallint) from public, anon, authenticated;

-- 4) cancelamento gravado só para o Dono (a função já recusa antes de ir à SEFAZ; aqui é a segunda trava)
do $$
declare d text := pg_get_functiondef('public._lin_nfce_gravar(uuid, bigint, jsonb)'::regprocedure);
        velho text := $t$if r.situacao <> 'autorizada' then raise exception 'Só nota autorizada pode ser cancelada'; end if;$t$;
        novo  text := $t$if r.situacao <> 'autorizada' then raise exception 'Só nota autorizada pode ser cancelada'; end if;
    if not public.lin_eh_dono() then raise exception 'Somente o Dono cancela a nota fiscal'; end if;$t$;
begin
  if (length(d) - length(replace(d, velho, ''))) / length(velho) <> 1 then
    raise exception '_lin_nfce_gravar não tem exatamente uma linha de cancelamento esperada: migração interrompida';
  end if;
  execute replace(d, velho, novo);
end $$;
revoke execute on function public._lin_nfce_gravar(uuid, bigint, jsonb) from public, anon, authenticated;

-- 5) resumo de uma venda para emitir a nota (o Estoque não lê as vendas das outras pela tabela): sem comissão
create or replace function public.lin_nfce_venda(p_venda bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v public.lin_vendas; cl public.lin_clientes;
begin
  if not (public.lin_eh_dono() or public.lin_controla_estoque()) then raise exception 'Somente o Dono ou o Estoque emitem a nota fiscal'; end if;
  select * into v from public.lin_vendas where id = p_venda;
  if v.id is null then raise exception 'Venda nº % não encontrada', p_venda; end if;
  select * into cl from public.lin_clientes where id = v.cliente_id;
  return jsonb_build_object(
    'venda', to_jsonb(v) - 'comissao_pct' - 'comissao_valor',
    'itens', coalesce((select jsonb_agg(jsonb_build_object('referencia', i.referencia, 'descricao', i.descricao, 'cor', i.cor, 'tamanho', i.tamanho,
                'edicao', i.edicao, 'quantidade', i.quantidade, 'valor_total', i.valor_total) order by i.id)
              from public.lin_venda_itens i where i.venda_id = v.id), '[]'::jsonb),
    'cliente', case when cl.id is null then null else jsonb_build_object('id', cl.id, 'nome', cl.nome, 'cpf', cl.cpf) end,
    'loja', (select nome from public.lin_lojas where id = v.loja_id));
end $$;
revoke execute on function public.lin_nfce_venda(bigint) from public, anon;
grant execute on function public.lin_nfce_venda(bigint) to authenticated;
