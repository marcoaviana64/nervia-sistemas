-- Sistema Linum 2.94 — NFC-e com DOIS emitentes: Linum Ipanema (padrão) e Linum Gávea (MEI, CNPJ da Rachel).
-- Pedido do Marco em 10/12/2026: "faça tudo usando como default NF emitida pela Linum Ipanema e na hora de gerar a NF eu
-- escolho trocar para gerar no CNPJ da Gávea" (o contador autorizou escolher quais notas saem pela Gávea, mesmo vendas feitas
-- na Gávea podendo sair por Ipanema até acertar tudo). A nota de transferência entre os locais fica para outra versão.
--
--   * lin_nfce_config passa a ter uma linha por emitente: id 1 = Linum Ipanema (a linha que já existe, sem mudar nada),
--     id 2 = Linum Gávea (MEI: CRT 4, CSOSN 102, CFOP 5102 — a Gávea revende o que a LTDA fabrica; série 1; homologação;
--     IE e endereço a preencher pelo Marco em Configurar NFC-e). Coluna nova "nome" (rótulo na tela).
--   * lin_nfce.emitente e lin_nfce_inut.emitente (padrão 1 = todas as notas e inutilizações que já existem são de Ipanema).
--     O número único passa a ser por emitente (cada CNPJ tem a sua numeração).
--   * _lin_nfce_preparar, _lin_nfce_ler, _lin_nfce_inut_preparar e lin_nfce_config_salvar ganham o emitente (padrão 1);
--     são recriadas IGUAIS às versões em uso (2.80 / 2.75 / 2.73) com só essa diferença.
--   * Uma venda continua com no máximo UMA nota ativa por ambiente (de qualquer emitente). Tentativa recusada de um emitente
--     não vira nota do outro: a tela avisa para inutilizar o número antes de trocar.
-- Nenhum dado existente muda (só a linha nova da Gávea e colunas com padrão).

-- ------------------------------------------------------------------ emitentes
alter table public.lin_nfce_config drop constraint if exists lin_nfce_config_id_check;
alter table public.lin_nfce_config add constraint lin_nfce_config_id_check check (id in (1, 2));
alter table public.lin_nfce_config add column if not exists nome text not null default '';
update public.lin_nfce_config set nome = 'Linum Ipanema' where id = 1 and nome = '';

insert into public.lin_nfce_config (id, nome, ambiente, cnpj, ie, razao, fantasia, crt, cfop, cfop_revenda, csosn, origem, serie,
  atualizado_nome)
values (2, 'Linum Gávea (MEI)', 2, '65353004000107', '', '', 'LINUM', '4', '5102', '5102', '102', '0', 1, 'criada na versão 2.94')
on conflict (id) do nothing;
-- o endereço, o município e as URLs do RJ ficam nos padrões da tabela (Rio de Janeiro); rua, CEP e IE: Configurar NFC-e

alter table public.lin_nfce add column if not exists emitente smallint not null default 1 references public.lin_nfce_config(id);
alter table public.lin_nfce drop constraint if exists lin_nfce_ambiente_serie_numero_key;
create unique index if not exists lin_nfce_numero on public.lin_nfce (emitente, ambiente, serie, numero);
alter table public.lin_nfce_inut add column if not exists emitente smallint not null default 1 references public.lin_nfce_config(id);
drop index if exists public.lin_nfce_inut_faixa;
create index if not exists lin_nfce_inut_faixa on public.lin_nfce_inut (emitente, ambiente, serie, ini);

-- ------------------------------------------------------------------ configuração (p.id = emitente; ausente = 1)
create or replace function public.lin_nfce_config_salvar(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare a public.lin_nfce_config; n public.lin_nfce_config; k text; eid smallint := coalesce(nullif(p ->> 'id', '')::smallint, 1);
  campos text[] := array['nome','ambiente','cnpj','ie','razao','fantasia','logradouro','numero','complemento','bairro','cod_municipio',
    'municipio','uf','cep','fone','crt','cfop','cfop_revenda','csosn','origem','serie','proximo_homolog','proximo_producao','url_qrcode','url_chave','info_adicional'];
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono configura a nota fiscal'; end if;
  select * into a from public.lin_nfce_config where id = eid for update;
  if a.id is null then raise exception 'Emitente não encontrado'; end if;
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
  if exists (select 1 from public.lin_nfce_config x where x.id <> eid and x.cnpj = n.cnpj) then
    raise exception 'Este CNPJ já é o do outro emitente';
  end if;
  if n.cnpj <> a.cnpj and exists (select 1 from public.lin_nfce where emitente = eid) then
    raise exception 'O CNPJ não muda depois que o emitente já tem notas';
  end if;
  if n.cep <> '' and length(n.cep) <> 8 then raise exception 'CEP com 8 dígitos'; end if;
  if length(n.cod_municipio) <> 7 then raise exception 'Código do município (IBGE) com 7 dígitos'; end if;
  if n.uf <> 'RJ' then raise exception 'Por enquanto a NFC-e do Linum só sai pelo RJ'; end if;
  if n.crt not in ('1', '4') then raise exception 'CRT: 1 (Simples Nacional) ou 4 (MEI)'; end if;
  if n.cfop !~ '^5\d{3}$' or n.cfop_revenda !~ '^5\d{3}$' then raise exception 'CFOP com 4 dígitos, começando por 5 (venda dentro do RJ)'; end if;
  if n.csosn not in ('102', '103', '300', '400') then raise exception 'CSOSN ainda não tratado (use 102)'; end if;
  if n.url_qrcode !~ '^https?://' then raise exception 'Endereço do QR Code tem de começar com https://'; end if;
  -- número já usado não volta para trás
  if n.serie = a.serie and (n.proximo_homolog < a.proximo_homolog or n.proximo_producao < a.proximo_producao)
     and exists (select 1 from public.lin_nfce where serie = n.serie and emitente = eid) then
    raise exception 'O próximo número não pode voltar para trás nesta série (já há notas emitidas)';
  end if;
  if n.ambiente = 1 and a.ambiente = 2 and (n.ie = '' or n.razao = '' or n.logradouro = '' or n.cep = '') then
    raise exception 'Para emitir em produção, preencha IE, razão social e endereço';
  end if;
  if trim(n.nome) = '' then n.nome := a.nome; end if;
  n.atualizado_em := now();
  n.atualizado_nome := coalesce((select nome from public.perfis where user_id = auth.uid()), '');
  update public.lin_nfce_config set
    nome = n.nome, ambiente = n.ambiente, cnpj = n.cnpj, ie = n.ie, razao = n.razao, fantasia = n.fantasia, logradouro = n.logradouro, numero = n.numero,
    complemento = n.complemento, bairro = n.bairro, cod_municipio = n.cod_municipio, municipio = n.municipio, uf = n.uf, cep = n.cep,
    fone = n.fone, crt = n.crt, cfop = n.cfop, cfop_revenda = n.cfop_revenda, csosn = n.csosn, origem = n.origem, serie = n.serie, proximo_homolog = n.proximo_homolog,
    proximo_producao = n.proximo_producao, url_qrcode = n.url_qrcode, url_chave = n.url_chave, info_adicional = n.info_adicional,
    atualizado_em = n.atualizado_em, atualizado_nome = n.atualizado_nome
  where id = eid;
  perform public._lin_auditar('linum_nfce_config', null, jsonb_build_object('emitente', eid, 'antes', to_jsonb(a) - 'atualizado_em' - 'atualizado_nome',
    'depois', to_jsonb(n) - 'atualizado_em' - 'atualizado_nome'));
end $$;
revoke execute on function public.lin_nfce_config_salvar(jsonb) from public, anon;
grant execute on function public.lin_nfce_config_salvar(jsonb) to authenticated;

-- ------------------------------------------------------------------ preparar (2.80 + emitente)
drop function if exists public._lin_nfce_preparar(uuid, bigint, text, text, text);
create or replace function public._lin_nfce_preparar(p_user uuid, p_venda bigint, p_cpf text,
  p_obs_nota text default '', p_obs_interna text default '', p_emitente smallint default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; v public.lin_vendas; r public.lin_nfce; itens jsonb; sem_ncm text; sem_ibpt text; cpf text; anterior text := '';
  obs_n text := left(regexp_replace(trim(coalesce(p_obs_nota, '')), '\s+', ' ', 'g'), 500);
  obs_i text := left(trim(coalesce(p_obs_interna, '')), 500);
  tab record; ibpt jsonb := null; v_nac boolean; outro text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono emite a nota fiscal (fase de testes)'; end if;
  select * into c from public.lin_nfce_config where id = coalesce(p_emitente, 1) for update;
  if c.id is null then raise exception 'Emitente não encontrado'; end if;
  -- Ipanema (1) continua como na 2.80; a Gávea só emite com os dados completos (sem eles a SEFAZ recusaria e o número se perderia)
  if c.id <> 1 and (c.ie = '' or c.razao = '' or c.logradouro = '' or c.cep = '') then
    raise exception 'Complete os dados do emitente % (IE, razão social e endereço) em Configurar NFC-e', c.nome;
  end if;
  select * into v from public.lin_vendas where id = p_venda;
  if v.id is null then raise exception 'Venda não encontrada'; end if;
  if v.cancelada_em is not null then raise exception 'Venda cancelada não tem nota fiscal'; end if;
  if coalesce(v.credito_usado, 0) > 0 and v.credito_usado >= v.valor_total then
    raise exception 'Venda paga inteira com crédito de troca/devolução: não emite nota fiscal, porque a nota já saiu na compra original da peça';
  end if;
  if exists (select 1 from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and situacao = 'autorizada') then
    raise exception 'Esta venda já tem NFC-e autorizada%', case when c.ambiente = 2 then ' (homologação)' else '' end;
  end if;
  -- tentativa sem autorização por OUTRO emitente: o número dela é do outro CNPJ
  select x.nome into outro from public.lin_nfce n join public.lin_nfce_config x on x.id = n.emitente
  where n.venda_id = v.id and n.ambiente = c.ambiente and n.situacao in ('enviando', 'rejeitada', 'erro') and n.emitente <> c.id limit 1;
  if outro is not null then
    raise exception 'Esta venda tem uma tentativa de nota pela % sem autorização: tente de novo por ela ou use "Inutilizar número" antes de emitir pela %', outro, c.nome;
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

  -- tentativa anterior sem autorização (do mesmo emitente): mesmo número e mesmo cNF
  select * into r from public.lin_nfce where venda_id = v.id and ambiente = c.ambiente and emitente = c.id
    and situacao in ('enviando', 'rejeitada', 'erro') for update;
  if r.id is not null then
    anterior := r.situacao;
    update public.lin_nfce set tentativas = tentativas + 1, dest_cpf = cpf, obs_nota = obs_n, obs_interna = obs_i, atualizado_em = now() where id = r.id returning * into r;
  else
    insert into public.lin_nfce (venda_id, emitente, ambiente, serie, numero, cnf, dest_cpf, obs_nota, obs_interna, valor, tentativas, criado_por, criado_nome)
    values (v.id, c.id, c.ambiente, c.serie, case when c.ambiente = 1 then c.proximo_producao else c.proximo_homolog end,
            lpad((floor(random() * 99999998) + 1)::bigint::text, 8, '0'), cpf, obs_n, obs_i, v.valor_total, 1, p_user,
            coalesce((select nome from public.perfis where user_id = p_user), ''))
    returning * into r;
    if c.ambiente = 1 then update public.lin_nfce_config set proximo_producao = proximo_producao + 1 where id = c.id;
    else update public.lin_nfce_config set proximo_homolog = proximo_homolog + 1 where id = c.id; end if;
  end if;

  return jsonb_build_object(
    'nfce', jsonb_build_object('id', r.id, 'emitente', r.emitente, 'ambiente', r.ambiente, 'serie', r.serie, 'numero', r.numero, 'cnf', r.cnf,
      'chave', r.chave, 'anterior', anterior, 'dest_cpf', r.dest_cpf, 'obs_nota', r.obs_nota),
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao',
    'venda', jsonb_build_object('id', v.id, 'loja', (select nome from public.lin_lojas where id = v.loja_id), 'data', v.data,
      'valor_total', v.valor_total, 'desconto', v.desconto, 'credito_usado', coalesce(v.credito_usado, 0), 'pagamentos', v.pagamentos, 'vendedora', v.vendedora_nome),
    'itens', coalesce(itens, '[]'::jsonb),
    'ibpt', ibpt);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text, smallint) from public, anon, authenticated;

-- ------------------------------------------------------------------ ler (configuração do emitente da nota; sem nota = p_emitente)
drop function if exists public._lin_nfce_ler(uuid, bigint);
create or replace function public._lin_nfce_ler(p_user uuid, p_id bigint, p_emitente smallint default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.lin_nfce; c public.lin_nfce_config;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono mexe na nota fiscal'; end if;
  if p_id is not null then
    select * into r from public.lin_nfce where id = p_id;
    if r.id is null then raise exception 'Nota não encontrada'; end if;
  end if;
  select * into c from public.lin_nfce_config where id = coalesce(r.emitente, p_emitente, 1);
  if c.id is null then raise exception 'Emitente não encontrado'; end if;
  return jsonb_build_object('nfce', case when r.id is null then null else to_jsonb(r) - 'xml' - 'cancel_xml' end,
    'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao');
end $$;
revoke execute on function public._lin_nfce_ler(uuid, bigint, smallint) from public, anon, authenticated;

-- ------------------------------------------------------------------ inutilização (2.75 + emitente)
drop function if exists public._lin_nfce_inut_preparar(uuid, bigint, integer, integer, integer, text);
create or replace function public._lin_nfce_inut_preparar(p_user uuid, p_nfce bigint, p_serie integer, p_ini integer, p_fim integer,
  p_motivo text, p_emitente smallint default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; r public.lin_nfce; amb smallint; ser int; a int; b int; prox int; i public.lin_nfce_inut;
  mot text := regexp_replace(trim(coalesce(p_motivo, '')), '\s+', ' ', 'g'); ids bigint[] := '{}'; eid smallint := coalesce(p_emitente, 1);
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono inutiliza números da nota fiscal'; end if;
  if length(mot) < 15 then raise exception 'A justificativa precisa de pelo menos 15 caracteres'; end if;
  if length(mot) > 255 then raise exception 'Justificativa com no máximo 255 caracteres'; end if;
  if p_nfce is not null then
    select * into r from public.lin_nfce where id = p_nfce for update;
    if r.id is null then raise exception 'Nota não encontrada'; end if;
    eid := r.emitente;
  end if;
  select * into c from public.lin_nfce_config where id = eid for update;
  if c.id is null then raise exception 'Emitente não encontrado'; end if;
  if r.id is not null then
    if r.situacao not in ('rejeitada', 'erro', 'enviando') then
      raise exception 'Só número de nota recusada ou sem resposta pode ser inutilizado (esta está %)', r.situacao;
    end if;
    if r.situacao = 'enviando' and r.atualizado_em > now() - interval '10 minutes' then
      raise exception 'Esta nota ainda está sendo enviada: aguarde alguns minutos e consulte na SEFAZ antes';
    end if;
    amb := r.ambiente; ser := r.serie; a := r.numero; b := r.numero; ids := array[r.id];
  else
    amb := c.ambiente; ser := coalesce(p_serie, c.serie); a := p_ini; b := p_fim;
    if a is null or b is null or a < 1 or b < a then raise exception 'Faixa de números inválida'; end if;
    if b - a >= 1000 then raise exception 'No máximo 1.000 números por vez'; end if;
    if ser < 0 or ser > 999 then raise exception 'Série inválida'; end if;
    prox := case when amb = 1 then c.proximo_producao else c.proximo_homolog end;
    if ser = c.serie and b > prox + 99 then
      raise exception 'A faixa passa muito do próximo número da série (%): confira os números', prox;
    end if;
    if exists (select 1 from public.lin_nfce where emitente = eid and ambiente = amb and serie = ser and numero between a and b) then
      raise exception 'Há nota do sistema nesta faixa: para nota recusada use "Inutilizar número" na própria nota; autorizada não se inutiliza';
    end if;
    if ser = c.serie and b >= prox then   -- reserva: o sistema não usa mais esses números
      if amb = 1 then update public.lin_nfce_config set proximo_producao = b + 1 where id = eid;
      else update public.lin_nfce_config set proximo_homolog = b + 1 where id = eid; end if;
    end if;
  end if;
  if exists (select 1 from public.lin_nfce_inut x where x.emitente = eid and x.ambiente = amb and x.serie = ser and x.ini <= b and x.fim >= a
             and (x.situacao = 'homologada' or (x.situacao = 'enviando' and x.atualizado_em > now() - interval '10 minutes'))) then
    raise exception 'Parte desta faixa já foi inutilizada (ou está sendo enviada agora)';
  end if;
  insert into public.lin_nfce_inut (emitente, ambiente, serie, ini, fim, motivo, nfce_ids, criado_por, criado_nome)
  values (eid, amb, ser, a, b, mot, ids, p_user, coalesce((select nome from public.perfis where user_id = p_user), ''))
  returning * into i;
  return jsonb_build_object('inut', jsonb_build_object('id', i.id, 'emitente', i.emitente, 'ambiente', i.ambiente, 'serie', i.serie, 'ini', i.ini, 'fim', i.fim,
    'motivo', i.motivo), 'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao');
end $$;
revoke execute on function public._lin_nfce_inut_preparar(uuid, bigint, integer, integer, integer, text, smallint) from public, anon, authenticated;
