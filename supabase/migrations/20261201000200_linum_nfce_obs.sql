-- Sistema Linum 2.73 — NFC-e: duas observações por nota e aviso de venda alta sem CPF (pedido do Marco em 01/12/2026:
-- "a maioria das notas não tem os dados dos clientes… pode fazer o aviso acima de R$ 10.000 e também campo de obs só da
-- Linum e outro que sai na NF").
--   * lin_nfce.obs_nota: sai na nota (infCpl do XML e impressa no DANFE), até 500 caracteres, gravada na emissão.
--   * lin_nfce.obs_interna: só a Linum vê (nunca vai para a SEFAZ), até 500; pode ser editada depois pela
--     lin_nfce_obs_salvar (Dono/admin, auditoria linum_nfce_obs com antes/depois).
--   * _lin_nfce_preparar recebe as duas (com padrão vazio: a chamada antiga, com 3 argumentos, continua valendo).
--   O aviso de R$ 10.000 sem CPF é só na tela (pede confirmação); a SEFAZ responde se recusar.
-- Só acrescenta colunas com padrão vazio: nada existente muda.

alter table public.lin_nfce add column if not exists obs_nota text not null default '';
alter table public.lin_nfce add column if not exists obs_interna text not null default '';

drop function if exists public._lin_nfce_preparar(uuid, bigint, text);
create or replace function public._lin_nfce_preparar(p_user uuid, p_venda bigint, p_cpf text,
  p_obs_nota text default '', p_obs_interna text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; v public.lin_vendas; r public.lin_nfce; itens jsonb; sem_ncm text; cpf text; anterior text := '';
  obs_n text := left(regexp_replace(trim(coalesce(p_obs_nota, '')), '\s+', ' ', 'g'), 500);
  obs_i text := left(trim(coalesce(p_obs_interna, '')), 500);
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono emite a nota fiscal (fase de testes)'; end if;
  select * into c from public.lin_nfce_config where id = 1 for update;
  select * into v from public.lin_vendas where id = p_venda;
  if v.id is null then raise exception 'Venda não encontrada'; end if;
  if v.cancelada_em is not null then raise exception 'Venda cancelada não tem nota fiscal'; end if;
  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao = 'autorizada') then
    raise exception 'Esta venda já tem NFC-e autorizada%', case when c.ambiente = 2 then ' (homologação)' else '' end;
  end if;
  cpf := regexp_replace(coalesce(p_cpf, ''), '\D', '', 'g');
  if cpf <> '' and length(cpf) <> 11 then raise exception 'CPF com 11 dígitos'; end if;

  select jsonb_agg(jsonb_build_object(
      'codigo', i.referencia,
      'descricao', concat_ws(' ', i.descricao, nullif(i.edicao, ''), nullif(i.cor, ''), nullif(i.tamanho, '')),
      'ncm', coalesce(cl.ncm, ''), 'cest', coalesce(cl.cest, ''),
      'quantidade', i.quantidade, 'preco_tabela', i.preco_tabela, 'valor_total', i.valor_total) order by i.id)
    into itens
  from public.lin_venda_itens i
  left join public.lin_variantes va on va.id = i.variante_id
  left join public.lin_produtos pr on pr.id = va.produto_id
  left join public.lin_classificacoes cl on cl.id = pr.classificacao_id
  where i.venda_id = v.id;
  select string_agg(distinct i.referencia || ' ' || i.descricao, ', ') into sem_ncm
  from public.lin_venda_itens i
  left join public.lin_variantes va on va.id = i.variante_id
  left join public.lin_produtos pr on pr.id = va.produto_id
  left join public.lin_classificacoes cl on cl.id = pr.classificacao_id
  where i.venda_id = v.id and coalesce(length(regexp_replace(cl.ncm, '\D', '', 'g')), 0) <> 8;
  if sem_ncm is not null then
    raise exception 'Peças sem NCM (classifique em Produtos → Editar peça → Classificação tributária): %', sem_ncm;
  end if;

  -- tentativa anterior sem autorização: mesmo número e mesmo cNF
  select * into r from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao in ('enviando', 'rejeitada', 'erro')
    for update;
  if r.id is not null then
    anterior := r.situacao;
    update public.lin_nfce set tentativas = tentativas + 1, dest_cpf = cpf, obs_nota = obs_n, obs_interna = obs_i, atualizado_em = now() where id = r.id returning * into r;
  else
    insert into public.lin_nfce (venda_id, ambiente, serie, numero, cnf, dest_cpf, obs_nota, obs_interna, valor, tentativas, criado_por, criado_nome)
    values (v.id, c.ambiente, c.serie, case when c.ambiente = 1 then c.proximo_producao else c.proximo_homolog end,
            lpad((floor(random() * 99999998) + 1)::bigint::text, 8, '0'), cpf, obs_n, obs_i, v.valor_total, 1, p_user,
            coalesce((select nome from public.perfis where user_id = p_user), ''))
    returning * into r;
    if c.ambiente = 1 then update public.lin_nfce_config set proximo_producao = proximo_producao + 1 where id = 1;
    else update public.lin_nfce_config set proximo_homolog = proximo_homolog + 1 where id = 1; end if;
  end if;

  return jsonb_build_object(
    'nfce', jsonb_build_object('id', r.id, 'ambiente', r.ambiente, 'serie', r.serie, 'numero', r.numero, 'cnf', r.cnf,
      'chave', r.chave, 'anterior', anterior, 'dest_cpf', r.dest_cpf, 'obs_nota', r.obs_nota),
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao',
    'venda', jsonb_build_object('id', v.id, 'loja', (select nome from public.lin_lojas where id = v.loja_id), 'data', v.data,
      'valor_total', v.valor_total, 'desconto', v.desconto, 'pagamentos', v.pagamentos, 'vendedora', v.vendedora_nome),
    'itens', coalesce(itens, '[]'::jsonb));
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text) from public, anon, authenticated;

create or replace function public.lin_nfce_obs_salvar(p_id bigint, p_texto text) returns void
language plpgsql security definer set search_path = public as $$
declare r public.lin_nfce; t text := left(trim(coalesce(p_texto, '')), 500);
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono mexe na nota fiscal'; end if;
  select * into r from public.lin_nfce where id = p_id for update;
  if r.id is null then raise exception 'Nota não encontrada'; end if;
  if t = r.obs_interna then return; end if;
  update public.lin_nfce set obs_interna = t, atualizado_em = now() where id = r.id;
  perform public._lin_auditar('linum_nfce_obs', null, jsonb_build_object('venda', r.venda_id, 'nfce', r.id, 'numero', r.numero,
    'antes', jsonb_build_object('obs_interna', r.obs_interna), 'depois', jsonb_build_object('obs_interna', t)));
end $$;
revoke execute on function public.lin_nfce_obs_salvar(bigint, text) from public, anon;
grant execute on function public.lin_nfce_obs_salvar(bigint, text) to authenticated;
