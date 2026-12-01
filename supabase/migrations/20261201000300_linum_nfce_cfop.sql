-- Sistema Linum 2.73 (continuação) — CFOP por peça: produção própria × revenda (Marco em 01/12/2026: "a grande maioria das
-- peças são produção própria; bolsa compramos para revender, colares também; roupas todas são fabricação própria").
--   * lin_classificacoes.revenda (padrão false = produção própria): marcadas como revenda as classificações Bolsa e Bijuteria.
--   * lin_nfce_config.cfop = CFOP da produção própria (passa de 5102 para 5101, venda de produção do estabelecimento) e
--     cfop_revenda novo (5102, venda de mercadoria adquirida de terceiros) — conferir com o contador.
--   * _lin_nfce_preparar devolve "revenda" em cada item; lin_nfce_config_salvar aceita cfop_revenda (CFOP 5xxx).
-- Só acrescenta colunas com padrão; os únicos dados alterados são a marca de revenda em 2 tipos de classificação e o CFOP
-- da configuração da NFC-e (ainda em homologação, sem nenhuma nota emitida).

alter table public.lin_classificacoes add column if not exists revenda boolean not null default false;
update public.lin_classificacoes set revenda = true where grupo = 'Acessórios' and (tipo_peca ilike 'Bolsa%' or tipo_peca ilike 'Bijuteria%');

alter table public.lin_nfce_config add column if not exists cfop_revenda text not null default '5102';
update public.lin_nfce_config set cfop = '5101' where id = 1 and cfop = '5102';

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
      'quantidade', i.quantidade, 'preco_tabela', i.preco_tabela, 'valor_total', i.valor_total,
      'revenda', coalesce(cl.revenda, false)) order by i.id)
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

create or replace function public.lin_nfce_config_salvar(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare a public.lin_nfce_config; n public.lin_nfce_config; k text;
  campos text[] := array['ambiente','cnpj','ie','razao','fantasia','logradouro','numero','complemento','bairro','cod_municipio',
    'municipio','uf','cep','fone','crt','cfop','cfop_revenda','csosn','origem','serie','proximo_homolog','proximo_producao','url_qrcode','url_chave','info_adicional'];
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono configura a nota fiscal'; end if;
  select * into a from public.lin_nfce_config where id = 1 for update;
  n := a;
  foreach k in array campos loop
    if p ? k then
      n := jsonb_populate_record(n, jsonb_build_object(k, case when k in ('ambiente','serie','proximo_homolog','proximo_producao')
        then p -> k else to_jsonb(trim(coalesce(p ->> k, ''))) end));
    end if;
  end loop;
  n.cnpj := regexp_replace(n.cnpj, '\D', '', 'g'); n.ie := regexp_replace(n.ie, '\D', '', 'g');
  n.cep := regexp_replace(n.cep, '\D', '', 'g'); n.fone := regexp_replace(n.fone, '\D', '', 'g');
  n.cod_municipio := regexp_replace(n.cod_municipio, '\D', '', 'g'); n.uf := upper(n.uf);
  if length(n.cnpj) <> 14 then raise exception 'CNPJ do emitente com 14 dígitos'; end if;
  if n.cep <> '' and length(n.cep) <> 8 then raise exception 'CEP com 8 dígitos'; end if;
  if length(n.cod_municipio) <> 7 then raise exception 'Código do município (IBGE) com 7 dígitos'; end if;
  if n.uf <> 'RJ' then raise exception 'Por enquanto a NFC-e do Linum só sai pelo RJ'; end if;
  if n.cfop !~ '^5\d{3}$' or n.cfop_revenda !~ '^5\d{3}$' then raise exception 'CFOP com 4 dígitos, começando por 5 (venda dentro do RJ)'; end if;
  if n.csosn not in ('102', '103', '300', '400') then raise exception 'CSOSN ainda não tratado (use 102)'; end if;
  if n.url_qrcode !~ '^https?://' then raise exception 'Endereço do QR Code tem de começar com https://'; end if;
  -- número já usado não volta para trás
  if n.serie = a.serie and (n.proximo_homolog < a.proximo_homolog or n.proximo_producao < a.proximo_producao)
     and exists (select 1 from public.lin_nfce where serie = n.serie) then
    raise exception 'O próximo número não pode voltar para trás nesta série (já há notas emitidas)';
  end if;
  if n.ambiente = 1 and a.ambiente = 2 and (n.ie = '' or n.razao = '' or n.logradouro = '' or n.cep = '') then
    raise exception 'Para emitir em produção, preencha IE, razão social e endereço';
  end if;
  n.atualizado_em := now();
  n.atualizado_nome := coalesce((select nome from public.perfis where user_id = auth.uid()), '');
  update public.lin_nfce_config set
    ambiente = n.ambiente, cnpj = n.cnpj, ie = n.ie, razao = n.razao, fantasia = n.fantasia, logradouro = n.logradouro, numero = n.numero,
    complemento = n.complemento, bairro = n.bairro, cod_municipio = n.cod_municipio, municipio = n.municipio, uf = n.uf, cep = n.cep,
    fone = n.fone, crt = n.crt, cfop = n.cfop, cfop_revenda = n.cfop_revenda, csosn = n.csosn, origem = n.origem, serie = n.serie, proximo_homolog = n.proximo_homolog,
    proximo_producao = n.proximo_producao, url_qrcode = n.url_qrcode, url_chave = n.url_chave, info_adicional = n.info_adicional,
    atualizado_em = n.atualizado_em, atualizado_nome = n.atualizado_nome
  where id = 1;
  perform public._lin_auditar('linum_nfce_config', null, jsonb_build_object('antes', to_jsonb(a) - 'atualizado_em' - 'atualizado_nome',
    'depois', to_jsonb(n) - 'atualizado_em' - 'atualizado_nome'));
end $$;
revoke execute on function public.lin_nfce_config_salvar(jsonb) from public, anon;
grant execute on function public.lin_nfce_config_salvar(jsonb) to authenticated;
