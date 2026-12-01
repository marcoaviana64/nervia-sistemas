-- Sistema Linum 2.75 — NFC-e: tributos aproximados (IBPT, Lei 12.741/2012) e inutilização de números (pedido do Marco em
-- 01/12/2026: "pode seguir com os tributos aproximados (IBPT) e a inutilização", itens que faltavam para emitir nota real).
--
-- Tributos aproximados:
--   * lin_ibpt: a tabela do IBPT ("De Olho no Imposto") do estado, importada pela tela (CSV que o Marco baixa no site do IBPT
--     com o CNPJ da Linum; vale por um semestre). Uma linha por NCM; a importação troca a tabela inteira da UF.
--     Leitura e importação só do Dono/admin (lin_ibpt_importar, auditoria linum_ibpt_importado).
--   * _lin_nfce_preparar devolve, por peça, as alíquotas do NCM (federal pela origem: nacional ou importado) e a fonte/chave
--     da tabela. Com tabela importada, peça cujo NCM não está nela é recusada ANTES de reservar número. Em PRODUÇÃO a tabela
--     é obrigatória; em homologação, sem tabela, a nota sai sem os tributos (como até a 2.74).
-- Inutilização (número reservado que nunca virou nota autorizada; RJ continua exigindo):
--   * lin_nfce.situacao ganha 'inutilizada' (a venda pode emitir de novo com outro número, como depois do cancelamento).
--   * lin_nfce_inut: cada pedido à SEFAZ (ambiente, série, faixa, justificativa, resultado, protocolo, XML procInutNFe).
--     Nada se apaga. Leitura só do Dono/admin.
--   * _lin_nfce_inut_preparar / _lin_nfce_inut_gravar: só para a função linum-nfce (service role). Por nota recusada/sem
--     resposta (a função consulta a chave antes: se estava autorizada, não inutiliza) ou por faixa de números sem nota.
--     Faixa que alcança o próximo número da série atual empurra o próximo número (os números ficam reservados).
-- Só acrescenta tabelas, colunas com padrão e funções; nenhuma nota existente muda.

-- ------------------------------------------------------------------ IBPT
create table if not exists public.lin_ibpt (
  uf              text not null,
  tipo            text not null default '0',          -- 0 = NCM (as linhas de NBS/serviço não são importadas)
  codigo          text not null check (codigo ~ '^\d{8}$'),
  ex              text not null default '',
  descricao       text not null default '',
  nacional        numeric(7,2) not null check (nacional between 0 and 100),
  importado       numeric(7,2) not null check (importado between 0 and 100),
  estadual        numeric(7,2) not null check (estadual between 0 and 100),
  municipal       numeric(7,2) not null check (municipal between 0 and 100),
  vigencia_inicio date,
  vigencia_fim    date,
  chave           text not null default '',
  versao          text not null default '',
  fonte           text not null default '',
  importado_em    timestamptz not null default now(),
  importado_nome  text not null default '',
  primary key (uf, tipo, codigo, ex)
);
alter table public.lin_ibpt enable row level security;
drop policy if exists lin_ibpt_ler on public.lin_ibpt;
create policy lin_ibpt_ler on public.lin_ibpt for select to authenticated using ((select public.lin_eh_dono()));
revoke insert, update, delete on public.lin_ibpt from anon, authenticated;
grant select on public.lin_ibpt to authenticated;

-- p = {uf, versao, chave, fonte, vigencia_inicio, vigencia_fim, linhas: [[codigo, ex, descricao, nacional, importado, estadual, municipal], …]}
create or replace function public.lin_ibpt_importar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; uf text := upper(trim(coalesce(p ->> 'uf', ''))); n int; antes jsonb; sem text[];
  ini date := nullif(p ->> 'vigencia_inicio', '')::date; fim date := nullif(p ->> 'vigencia_fim', '')::date;
  nome text := coalesce((select nome from public.perfis where user_id = auth.uid()), '');
begin
  if not public.lin_eh_dono() then raise exception 'Somente o Dono importa a tabela do IBPT'; end if;
  select * into c from public.lin_nfce_config where id = 1;
  if uf <> c.uf then raise exception 'A tabela tem de ser a do % (estado da loja); veio %', c.uf, coalesce(nullif(uf, ''), 'sem estado'); end if;
  if trim(coalesce(p ->> 'chave', '')) = '' then raise exception 'Arquivo sem a chave do IBPT (baixe de novo no site do IBPT com o CNPJ da Linum)'; end if;
  if ini is null or fim is null or fim < ini then raise exception 'Vigência da tabela inválida'; end if;
  if jsonb_typeof(p -> 'linhas') <> 'array' or jsonb_array_length(p -> 'linhas') < 100 then
    raise exception 'O arquivo tem poucas linhas de NCM: confira se é a tabela do IBPT do estado';
  end if;
  select jsonb_build_object('versao', max(versao), 'chave', max(chave), 'vigencia_fim', max(vigencia_fim), 'linhas', count(*))
    into antes from public.lin_ibpt where lin_ibpt.uf = c.uf;
  delete from public.lin_ibpt where lin_ibpt.uf = c.uf;
  insert into public.lin_ibpt (uf, tipo, codigo, ex, descricao, nacional, importado, estadual, municipal, vigencia_inicio, vigencia_fim,
    chave, versao, fonte, importado_nome)
  select distinct on (regexp_replace(l ->> 0, '\D', '', 'g'), trim(coalesce(l ->> 1, '')))
    c.uf, '0', regexp_replace(l ->> 0, '\D', '', 'g'), trim(coalesce(l ->> 1, '')), left(coalesce(l ->> 2, ''), 120),
    (l ->> 3)::numeric, (l ->> 4)::numeric, (l ->> 5)::numeric, (l ->> 6)::numeric, ini, fim,
    trim(p ->> 'chave'), left(trim(coalesce(p ->> 'versao', '')), 30), left(trim(coalesce(p ->> 'fonte', '')), 60), nome
  from jsonb_array_elements(p -> 'linhas') l;
  get diagnostics n = row_count;
  -- NCMs das classificações em uso que a tabela não tem (a nota dessas peças seria recusada)
  select array_agg(distinct regexp_replace(cl.ncm, '\D', '', 'g')) into sem
  from public.lin_classificacoes cl
  where cl.ativo and length(regexp_replace(cl.ncm, '\D', '', 'g')) = 8
    and exists (select 1 from public.lin_produtos pr where pr.classificacao_id = cl.id)
    and not exists (select 1 from public.lin_ibpt b where b.uf = c.uf and b.tipo = '0' and b.codigo = regexp_replace(cl.ncm, '\D', '', 'g'));
  perform public._lin_auditar('linum_ibpt_importado', null, jsonb_build_object('uf', c.uf, 'versao', p ->> 'versao', 'chave', p ->> 'chave',
    'vigencia_inicio', ini, 'vigencia_fim', fim, 'linhas', n, 'ncm_sem_aliquota', coalesce(to_jsonb(sem), '[]'::jsonb), 'antes', antes));
  return jsonb_build_object('linhas', n, 'ncm_sem_aliquota', coalesce(to_jsonb(sem), '[]'::jsonb));
end $$;
revoke execute on function public.lin_ibpt_importar(jsonb) from public, anon;
grant execute on function public.lin_ibpt_importar(jsonb) to authenticated;

-- reserva o número e devolve o que a função precisa (2.73 + alíquotas do IBPT por peça)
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
      'valor_total', v.valor_total, 'desconto', v.desconto, 'pagamentos', v.pagamentos, 'vendedora', v.vendedora_nome),
    'itens', coalesce(itens, '[]'::jsonb),
    'ibpt', ibpt);
end $$;
revoke execute on function public._lin_nfce_preparar(uuid, bigint, text, text, text) from public, anon, authenticated;

-- ------------------------------------------------------------------ inutilização
alter table public.lin_nfce drop constraint if exists lin_nfce_situacao_check;
alter table public.lin_nfce add constraint lin_nfce_situacao_check
  check (situacao in ('enviando', 'autorizada', 'rejeitada', 'erro', 'cancelada', 'inutilizada'));
alter table public.lin_nfce add column if not exists inut_id bigint;
drop index if exists public.lin_nfce_venda_ativa;
create unique index if not exists lin_nfce_venda_ativa on public.lin_nfce (venda_id, ambiente) where situacao not in ('cancelada', 'inutilizada');

create table if not exists public.lin_nfce_inut (
  id           bigserial primary key,
  ambiente     smallint not null check (ambiente in (1, 2)),
  serie        integer not null,
  ini          integer not null check (ini >= 1),
  fim          integer not null,
  motivo       text not null check (length(motivo) between 15 and 255),
  nfce_ids     bigint[] not null default '{}',
  situacao     text not null default 'enviando' check (situacao in ('enviando', 'homologada', 'rejeitada', 'erro')),
  cstat        text not null default '',
  xmotivo      text not null default '',
  protocolo    text not null default '',
  xml          text not null default '',          -- procInutNFe (homologada) ou o pedido assinado
  criado_por   uuid,
  criado_nome  text not null default '',
  criado_em    timestamptz not null default now(),
  atualizado_em timestamptz not null default now(),
  check (fim >= ini)
);
create index if not exists lin_nfce_inut_faixa on public.lin_nfce_inut (ambiente, serie, ini);
alter table public.lin_nfce_inut enable row level security;
drop policy if exists lin_nfce_inut_ler on public.lin_nfce_inut;
create policy lin_nfce_inut_ler on public.lin_nfce_inut for select to authenticated using ((select public.lin_eh_dono()));
revoke insert, update, delete on public.lin_nfce_inut from anon, authenticated;
grant select on public.lin_nfce_inut to authenticated;
drop trigger if exists lin_nfce_inut_sem_apagar on public.lin_nfce_inut;
create trigger lin_nfce_inut_sem_apagar before delete on public.lin_nfce_inut for each row execute function public.lin_nfce_sem_apagar();

-- reserva o pedido de inutilização (só service role). p_nfce = nota recusada/sem resposta; ou faixa (série, ini, fim) sem nota.
create or replace function public._lin_nfce_inut_preparar(p_user uuid, p_nfce bigint, p_serie integer, p_ini integer, p_fim integer,
  p_motivo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c public.lin_nfce_config; r public.lin_nfce; amb smallint; ser int; a int; b int; prox int; i public.lin_nfce_inut;
  mot text := regexp_replace(trim(coalesce(p_motivo, '')), '\s+', ' ', 'g'); ids bigint[] := '{}';
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  if p_user is null or not public.lin_eh_dono() then raise exception 'Somente o Dono inutiliza números da nota fiscal'; end if;
  if length(mot) < 15 then raise exception 'A justificativa precisa de pelo menos 15 caracteres'; end if;
  if length(mot) > 255 then raise exception 'Justificativa com no máximo 255 caracteres'; end if;
  select * into c from public.lin_nfce_config where id = 1 for update;
  if p_nfce is not null then
    select * into r from public.lin_nfce where id = p_nfce for update;
    if r.id is null then raise exception 'Nota não encontrada'; end if;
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
    if exists (select 1 from public.lin_nfce where ambiente = amb and serie = ser and numero between a and b) then
      raise exception 'Há nota do sistema nesta faixa: para nota recusada use "Inutilizar número" na própria nota; autorizada não se inutiliza';
    end if;
    if ser = c.serie and b >= prox then   -- reserva: o sistema não usa mais esses números
      if amb = 1 then update public.lin_nfce_config set proximo_producao = b + 1 where id = 1;
      else update public.lin_nfce_config set proximo_homolog = b + 1 where id = 1; end if;
    end if;
  end if;
  if exists (select 1 from public.lin_nfce_inut x where x.ambiente = amb and x.serie = ser and x.ini <= b and x.fim >= a
             and (x.situacao = 'homologada' or (x.situacao = 'enviando' and x.atualizado_em > now() - interval '10 minutes'))) then
    raise exception 'Parte desta faixa já foi inutilizada (ou está sendo enviada agora)';
  end if;
  insert into public.lin_nfce_inut (ambiente, serie, ini, fim, motivo, nfce_ids, criado_por, criado_nome)
  values (amb, ser, a, b, mot, ids, p_user, coalesce((select nome from public.perfis where user_id = p_user), ''))
  returning * into i;
  return jsonb_build_object('inut', jsonb_build_object('id', i.id, 'ambiente', i.ambiente, 'serie', i.serie, 'ini', i.ini, 'fim', i.fim,
    'motivo', i.motivo), 'config', to_jsonb(c) - 'proximo_homolog' - 'proximo_producao');
end $$;
revoke execute on function public._lin_nfce_inut_preparar(uuid, bigint, integer, integer, integer, text) from public, anon, authenticated;

create or replace function public._lin_nfce_inut_gravar(p_user uuid, p_id bigint, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare i public.lin_nfce_inut; sit text := p ->> 'situacao';
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  select * into i from public.lin_nfce_inut where id = p_id for update;
  if i.id is null then raise exception 'Pedido de inutilização não encontrado'; end if;
  if i.situacao = 'homologada' then raise exception 'Inutilização já homologada'; end if;
  if sit not in ('enviando', 'homologada', 'rejeitada', 'erro') then raise exception 'Situação inválida'; end if;
  update public.lin_nfce_inut set situacao = sit, cstat = coalesce(p ->> 'cstat', ''), xmotivo = coalesce(left(p ->> 'xmotivo', 500), ''),
    protocolo = coalesce(p ->> 'protocolo', ''), xml = coalesce(p ->> 'xml', xml), atualizado_em = now()
  where id = i.id;
  if sit = 'homologada' then
    update public.lin_nfce set situacao = 'inutilizada', inut_id = i.id, atualizado_em = now()
    where id = any(i.nfce_ids) and situacao in ('rejeitada', 'erro', 'enviando');
  end if;
  if sit <> 'enviando' then
    perform public._lin_auditar(case sit when 'homologada' then 'linum_nfce_inutilizada' else 'linum_nfce_inutilizacao_recusada' end, null,
      jsonb_build_object('inutilizacao', i.id, 'ambiente', i.ambiente, 'serie', i.serie, 'ini', i.ini, 'fim', i.fim, 'motivo', i.motivo,
        'nfce', to_jsonb(i.nfce_ids), 'cstat', p ->> 'cstat', 'xmotivo', p ->> 'xmotivo', 'protocolo', p ->> 'protocolo'));
  end if;
end $$;
revoke execute on function public._lin_nfce_inut_gravar(uuid, bigint, jsonb) from public, anon, authenticated;

-- _lin_nfce_gravar (2.72) igual, com a nota inutilizada também fora de alteração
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
  if r.situacao = 'inutilizada' then raise exception 'O número desta nota foi inutilizado na SEFAZ'; end if;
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
