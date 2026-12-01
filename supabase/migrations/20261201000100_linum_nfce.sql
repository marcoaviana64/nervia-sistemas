-- Sistema Linum 2.72 — NFC-e (nota fiscal de consumidor eletrônica, modelo 65) emitida a partir da venda.
-- Pedido do Marco em 01/12/2026: hoje a nota sai à mão pela Tiny (só quando a cliente pede), acertando peça e NCM a cada vez;
-- a emissão no Linum completa o sistema que já está em produção. Fase 1 = testes no ambiente de HOMOLOGAÇÃO da SEFAZ (sem valor
-- fiscal); a produção só depois da aprovação do Marco e do contador (troca de ambiente na configuração).
-- Decisões do Marco (01/12/2026): por enquanto sai com o CNPJ da Linum Ipanema para as duas lojas (rever: a Gávea pode precisar
-- do próprio CNPJ/IE); a Linum é microempresa (Simples Nacional: CRT 1, CSOSN 102 — confirmar com o contador); devolução continua
-- manual (nota de devolução fica para uma versão nova); a maquininha não é integrada (tpIntegra 2; integração = próximo plano).
--
--   * lin_nfce_config: UMA linha com os dados do emitente, regras fiscais, série e próximos números por ambiente, endereços do QR Code.
--     Leitura e escrita só do Dono/admin (lin_nfce_config_salvar, auditoria linum_nfce_config com antes/depois).
--   * lin_nfce: uma linha por venda × ambiente com número reservado. Rejeitada ou com erro = tenta de novo com o MESMO número
--     e o mesmo cNF (antes, a função consulta a chave na SEFAZ se a tentativa anterior ficou sem resposta). Nada se apaga.
--   * _lin_nfce_preparar / _lin_nfce_gravar: só para a função linum-nfce (service role), que monta, assina e envia o XML.
-- Só cria tabelas e funções novas: nenhum dado existente do Linum muda.

create table if not exists public.lin_nfce_config (
  id               smallint primary key default 1 check (id = 1),
  ambiente         smallint not null default 2 check (ambiente in (1, 2)),   -- 1 produção, 2 homologação
  cnpj             text not null default '46469501000112',
  ie               text not null default '',
  razao            text not null default '',
  fantasia         text not null default 'LINUM',
  logradouro       text not null default '',
  numero           text not null default '',
  complemento      text not null default '',
  bairro           text not null default '',
  cod_municipio    text not null default '3304557',      -- Rio de Janeiro (IBGE)
  municipio        text not null default 'Rio de Janeiro',
  uf               text not null default 'RJ',
  cep              text not null default '',
  fone             text not null default '',
  crt              text not null default '1',            -- 1 = Simples Nacional
  cfop             text not null default '5102',         -- venda de mercadoria (conferir com o contador)
  csosn            text not null default '102',          -- Simples sem permissão de crédito
  origem           text not null default '0',            -- nacional
  serie            integer not null default 2 check (serie between 0 and 889),   -- diferente da série usada na Tiny
  proximo_homolog  integer not null default 1 check (proximo_homolog >= 1),
  proximo_producao integer not null default 1 check (proximo_producao >= 1),
  url_qrcode       text not null default 'https://consultadfe.fazenda.rj.gov.br/consultaNFCe/QRCode',
  url_chave        text not null default 'www.fazenda.rj.gov.br/nfce/consulta',
  info_adicional   text not null default '',
  atualizado_em    timestamptz not null default now(),
  atualizado_nome  text not null default ''
);
insert into public.lin_nfce_config (id) values (1) on conflict do nothing;
alter table public.lin_nfce_config enable row level security;
drop policy if exists lin_nfce_config_ler on public.lin_nfce_config;
create policy lin_nfce_config_ler on public.lin_nfce_config for select to authenticated using ((select public.lin_eh_dono()));
revoke insert, update, delete on public.lin_nfce_config from anon, authenticated;
grant select on public.lin_nfce_config to authenticated;

create table if not exists public.lin_nfce (
  id             bigserial primary key,
  venda_id       bigint not null references public.lin_vendas(id),
  ambiente       smallint not null check (ambiente in (1, 2)),
  serie          integer not null,
  numero         integer not null,
  cnf            text not null,
  chave          text not null default '',
  situacao       text not null default 'enviando' check (situacao in ('enviando', 'autorizada', 'rejeitada', 'erro', 'cancelada')),
  cstat          text not null default '',
  xmotivo        text not null default '',
  protocolo      text not null default '',
  dh_emissao     text not null default '',
  autorizada_em  timestamptz,
  valor          numeric(12,2) not null default 0,
  dest_cpf       text not null default '',
  qrcode         text not null default '',
  url_chave      text not null default '',
  xml            text not null default '',           -- nfeProc (autorizada) ou o NFe assinado da última tentativa
  tentativas     integer not null default 0,
  criado_por     uuid,
  criado_nome    text not null default '',
  criado_em      timestamptz not null default now(),
  atualizado_em  timestamptz not null default now(),
  cancelada_em   timestamptz,
  cancel_motivo  text not null default '',
  cancel_protocolo text not null default '',
  cancel_xml     text not null default '',
  unique (ambiente, serie, numero)
);
create unique index if not exists lin_nfce_venda_ativa on public.lin_nfce (venda_id, ambiente) where situacao <> 'cancelada';
create index if not exists lin_nfce_venda on public.lin_nfce (venda_id);
alter table public.lin_nfce enable row level security;
drop policy if exists lin_nfce_ler on public.lin_nfce;
create policy lin_nfce_ler on public.lin_nfce for select to authenticated using ((select public.lin_eh_dono()));
revoke insert, update, delete on public.lin_nfce from anon, authenticated;
grant select on public.lin_nfce to authenticated;

-- nada se apaga (nota fiscal é documento: guardar 5 anos)
create or replace function public.lin_nfce_sem_apagar() returns trigger language plpgsql as $$
begin raise exception 'Nota fiscal não se apaga'; end $$;
drop trigger if exists lin_nfce_sem_apagar on public.lin_nfce;
create trigger lin_nfce_sem_apagar before delete on public.lin_nfce for each row execute function public.lin_nfce_sem_apagar();

-- configuração (Dono/admin): chave ausente = mantém
create or replace function public.lin_nfce_config_salvar(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare a public.lin_nfce_config; n public.lin_nfce_config; k text;
  campos text[] := array['ambiente','cnpj','ie','razao','fantasia','logradouro','numero','complemento','bairro','cod_municipio',
    'municipio','uf','cep','fone','crt','cfop','csosn','origem','serie','proximo_homolog','proximo_producao','url_qrcode','url_chave','info_adicional'];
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
    fone = n.fone, crt = n.crt, cfop = n.cfop, csosn = n.csosn, origem = n.origem, serie = n.serie, proximo_homolog = n.proximo_homolog,
    proximo_producao = n.proximo_producao, url_qrcode = n.url_qrcode, url_chave = n.url_chave, info_adicional = n.info_adicional,
    atualizado_em = n.atualizado_em, atualizado_nome = n.atualizado_nome
  where id = 1;
  perform public._lin_auditar('linum_nfce_config', null, jsonb_build_object('antes', to_jsonb(a) - 'atualizado_em' - 'atualizado_nome',
    'depois', to_jsonb(n) - 'atualizado_em' - 'atualizado_nome'));
end $$;
revoke execute on function public.lin_nfce_config_salvar(jsonb) from public, anon;
grant execute on function public.lin_nfce_config_salvar(jsonb) to authenticated;

-- reserva o número e devolve tudo o que a função precisa para montar a nota (só service role)
create or replace function public._lin_nfce_preparar(p_user uuid, p_venda bigint, p_cpf text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; v public.lin_vendas; r public.lin_nfce; itens jsonb; sem_ncm text; cpf text; anterior text := '';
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
    update public.lin_nfce set tentativas = tentativas + 1, dest_cpf = cpf, atualizado_em = now() where id = r.id returning * into r;
  else
    insert into public.lin_nfce (venda_id, ambiente, serie, numero, cnf, dest_cpf, valor, tentativas, criado_por, criado_nome)
    values (v.id, c.ambiente, c.serie, case when c.ambiente = 1 then c.proximo_producao else c.proximo_homolog end,
            lpad((floor(random() * 99999998) + 1)::bigint::text, 8, '0'), cpf, v.valor_total, 1, p_user,
            coalesce((select nome from public.perfis where user_id = p_user), ''))
    returning * into r;
    if c.ambiente = 1 then update public.lin_nfce_config set proximo_producao = proximo_producao + 1 where id = 1;
    else update public.lin_nfce_config set proximo_homolog = proximo_homolog + 1 where id = 1; end if;
  end if;

  return jsonb_build_object(
    'nfce', jsonb_build_object('id', r.id, 'ambiente', r.ambiente, 'serie', r.serie, 'numero', r.numero, 'cnf', r.cnf,
      'chave', r.chave, 'anterior', anterior, 'dest_cpf', r.dest_cpf),
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao',
    'venda', jsonb_build_object('id', v.id, 'loja', (select nome from public.lin_lojas where id = v.loja_id), 'data', v.data,
      'valor_total', v.valor_total, 'desconto', v.desconto, 'pagamentos', v.pagamentos, 'vendedora', v.vendedora_nome),
    'itens', coalesce(itens, '[]'::jsonb));
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text) from public, anon, authenticated;

-- grava o resultado de cada tentativa (só service role), com auditoria
create or replace function public._lin_nfce_gravar(p_user uuid, p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare r public.lin_nfce; acao text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  select * into r from public.lin_nfce where id = p_id for update;
  if r.id is null then raise exception 'Nota não encontrada'; end if;
  if p ->> 'situacao' = 'cancelada' then
    if r.situacao <> 'autorizada' then raise exception 'Só nota autorizada pode ser cancelada'; end if;
    update public.lin_nfce set situacao = 'cancelada', cancelada_em = now(), cancel_motivo = coalesce(p ->> 'motivo', ''),
      cancel_protocolo = coalesce(p ->> 'protocolo', ''), cancel_xml = coalesce(p ->> 'xml', ''), atualizado_em = now()
    where id = r.id;
    perform public._lin_auditar('linum_nfce_cancelada', null, jsonb_build_object('venda', r.venda_id, 'nfce', r.id, 'ambiente', r.ambiente,
      'serie', r.serie, 'numero', r.numero, 'chave', r.chave, 'protocolo', p ->> 'protocolo', 'motivo', p ->> 'motivo'));
    return;
  end if;
  if r.situacao in ('autorizada', 'cancelada') then raise exception 'Nota já autorizada'; end if;
  update public.lin_nfce set
    situacao = p ->> 'situacao', cstat = coalesce(p ->> 'cstat', ''), xmotivo = coalesce(left(p ->> 'xmotivo', 500), ''),
    protocolo = coalesce(p ->> 'protocolo', ''), chave = coalesce(nullif(p ->> 'chave', ''), chave),
    dh_emissao = coalesce(p ->> 'dh_emissao', dh_emissao), qrcode = coalesce(p ->> 'qrcode', qrcode), url_chave = coalesce(p ->> 'url_chave', url_chave),
    valor = coalesce((p ->> 'valor')::numeric, valor), xml = coalesce(p ->> 'xml', xml),
    autorizada_em = case when p ->> 'situacao' = 'autorizada' then coalesce((p ->> 'autorizada_em')::timestamptz, now()) else autorizada_em end,
    atualizado_em = now()
  where id = r.id;
  acao := case p ->> 'situacao' when 'autorizada' then 'linum_nfce_autorizada' when 'rejeitada' then 'linum_nfce_rejeitada'
          when 'erro' then 'linum_nfce_erro' else null end;
  if acao is not null then
    perform public._lin_auditar(acao, null, jsonb_build_object('venda', r.venda_id, 'nfce', r.id, 'ambiente', r.ambiente, 'serie', r.serie,
      'numero', r.numero, 'chave', p ->> 'chave', 'cstat', p ->> 'cstat', 'xmotivo', p ->> 'xmotivo', 'protocolo', p ->> 'protocolo',
      'valor', p ->> 'valor', 'tentativa', r.tentativas));
  end if;
end $$;
revoke execute on function public._lin_nfce_gravar(uuid, bigint, jsonb) from public, anon, authenticated;

-- leitura de uma nota para cancelar/consultar (só service role; confere que quem pediu é Dono) e a configuração
create or replace function public._lin_nfce_ler(p_user uuid, p_id bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.lin_nfce; c public.lin_nfce_config;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono mexe na nota fiscal'; end if;
  select * into c from public.lin_nfce_config where id = 1;
  if p_id is not null then
    select * into r from public.lin_nfce where id = p_id;
    if r.id is null then raise exception 'Nota não encontrada'; end if;
  end if;
  return jsonb_build_object('nfce', case when r.id is null then null else to_jsonb(r) - 'xml' - 'cancel_xml' end,
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao');
end $$;
revoke execute on function public._lin_nfce_ler(uuid, bigint) from public, anon, authenticated;
