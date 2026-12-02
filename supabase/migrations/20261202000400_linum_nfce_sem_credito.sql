-- Sistema Linum 2.80 — venda com crédito de troca/devolução (decisões do Marco em 02/12/2026: "nestes casos não pode deixar
-- emitir NF, pois teoricamente a NF foi emitida na compra da peça" e "a NF pode informar desconto pelo crédito que a cliente
-- já tem e a NF sai somente da diferença paga"):
--   * paga INTEIRA com crédito (credito_usado >= valor_total): não emite NFC-e (recusa antes de reservar número);
--   * paga em parte com crédito: a nota sai só da diferença — a função linum-nfce soma o crédito ao desconto geral (vDesc) e
--     tira o pagamento "crédito em loja" (tPag 21 deixa de ser usado).
-- _lin_nfce_preparar recriada IGUAL à da 2.75 (20261202000100) com duas mudanças: a recusa acima e "credito_usado" no bloco
-- "venda" devolvido à função. Nenhum dado muda.
create or replace function public._lin_nfce_preparar(p_user uuid, p_venda bigint, p_cpf text,
  p_obs_nota text default '', p_obs_interna text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; v public.lin_vendas; r public.lin_nfce; itens jsonb; sem_ncm text; sem_ibpt text; cpf text; anterior text := '';
  obs_n text := left(regexp_replace(trim(coalesce(p_obs_nota, '')), '\s+', ' ', 'g'), 500);
  obs_i text := left(trim(coalesce(p_obs_interna, '')), 500);
  tab record; ibpt jsonb := null; v_nac boolean;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono emite a nota fiscal (fase de testes)'; end if;
  select * into c from public.lin_nfce_config where id = 1 for update;
  select * into v from public.lin_vendas where id = p_venda;
  if v.id is null then raise exception 'Venda não encontrada'; end if;
  if v.cancelada_em is not null then raise exception 'Venda cancelada não tem nota fiscal'; end if;
  if coalesce(v.credito_usado, 0) > 0 and v.credito_usado >= v.valor_total then
    raise exception 'Venda paga inteira com crédito de troca/devolução: não emite nota fiscal, porque a nota já saiu na compra original da peça';
  end if;
  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao = 'autorizada') then
    raise exception 'Esta venda já tem NFC-e autorizada%', case when c.ambiente = 2 then ' (homologação)' else '' end;
  end if;
  cpf := regexp_replace(coalesce(p_cpf, ''), '\D', '', 'g');
  if cpf <> '' and length(cpf) <> 11 then raise exception 'CPF com 11 dígitos'; end if;

  -- tabela do IBPT (tributos aproximados): obrigatória em produção
  select count(*) as n, max(chave) as chave, max(versao) as versao, max(fonte) as fonte, max(vigencia_fim) as fim into tab
  from public.lin_ibpt where uf = c.uf and tipo = '0';
  if tab.n = 0 then
    if c.ambiente = 1 then
      raise exception 'Para emitir em produção, importe a tabela do IBPT (tributos aproximados, Lei 12.741/2012) em Configurar NFC-e';
    end if;
  else
    ibpt := jsonb_build_object('chave', tab.chave, 'versao', tab.versao, 'fonte', tab.fonte, 'vigencia_fim', tab.fim);
  end if;
  v_nac := coalesce(c.origem, '0') in ('0', '3', '4', '5', '8');

  select jsonb_agg(jsonb_build_object(
      'codigo', i.referencia,
      'descricao', concat_ws(' ', i.descricao, nullif(i.edicao, ''), nullif(i.cor, ''), nullif(i.tamanho, '')),
      'ncm', coalesce(cl.ncm, ''), 'cest', coalesce(cl.cest, ''),
      'quantidade', i.quantidade, 'preco_tabela', i.preco_tabela, 'valor_total', i.valor_total,
      'revenda', coalesce(cl.revenda, false),
      'ibpt', case when b.codigo is null then null else jsonb_build_object('federal', case when v_nac then b.nacional else b.importado end,
        'estadual', b.estadual, 'municipal', b.municipal) end) order by i.id)
    into itens
  from public.lin_venda_itens i
  left join public.lin_variantes va on va.id = i.variante_id
  left join public.lin_produtos pr on pr.id = va.produto_id
  left join public.lin_classificacoes cl on cl.id = pr.classificacao_id
  left join lateral (select * from public.lin_ibpt x where x.uf = c.uf and x.tipo = '0' and x.codigo = regexp_replace(cl.ncm, '\D', '', 'g')
    order by (x.ex = '') desc, x.ex limit 1) b on true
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
  if ibpt is not null then
    select string_agg(distinct x ->> 'ncm', ', ') into sem_ibpt from jsonb_array_elements(itens) x where x -> 'ibpt' = 'null'::jsonb;
    if sem_ibpt is not null then
      raise exception 'A tabela do IBPT importada não tem o NCM % (tributos aproximados): importe a tabela nova em Configurar NFC-e', sem_ibpt;
    end if;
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
      'valor_total', v.valor_total, 'desconto', v.desconto, 'credito_usado', coalesce(v.credito_usado, 0), 'pagamentos', v.pagamentos, 'vendedora', v.vendedora_nome),
    'itens', coalesce(itens, '[]'::jsonb),
    'ibpt', ibpt);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text) from public, anon, authenticated;
