-- Sistema Linum 3.9 — Importar NF-e de compra (pedido do Marco em 08/12/2026).
-- A Dona ou o Estoque escolhe uma NF-e recebida pela Linum que o Buscador já baixou (nf_notas, XML no bucket nf-xml)
-- ou envia o XML; cada item liga a uma peça existente ou cria peça nova (preço de venda R$ 0 = não vende até a Dona
-- definir, regra da 2.82), entra no estoque da loja escolhida e a peça nova ganha a ficha de custo (matéria-prima =
-- custo unitário, gasto 1, como foi feito à mão na NF-e 12822912 em 08/12/2026). Tudo numa transação, com auditoria.
-- O SERVIDOR lê o XML (xpath) e calcula quantidade e custo de cada item; a tela só diz o que fazer com cada item.
-- Custo unitário = (vProd − vDesc + vFrete + vSeg + vOutro + vIPI + vICMSST) ÷ quantidade, 2 casas.
-- A mesma nota não entra duas vezes (lin_nfe_compras.chave única); nota já importada como rolos na Produção é recusada.
-- A nota lançada à mão (auditoria linum_nfe_compra_importada de 08/12/2026) entra aqui como já importada.
-- Nada existente é alterado: tabela nova, coluna nova em lin_movimentos (vazia), funções novas, policy nova de leitura.

create table if not exists public.lin_nfe_compras (
  id            bigint generated always as identity primary key,
  chave         text not null unique check (chave ~ '^[0-9]{44}$'),
  numero        text not null default '',
  emitente      text not null default '',
  emit_doc      text not null default '',
  data_emissao  date,
  valor         numeric(12,2),
  loja_id       uuid references public.lin_lojas(id),
  origem        text not null default 'buscador' check (origem in ('buscador', 'arquivo', 'manual')),
  pecas         int not null default 0,
  itens         jsonb not null default '[]',
  criado_por    uuid,
  criado_nome   text not null default '',
  criado_em     timestamptz not null default now()
);
alter table public.lin_nfe_compras enable row level security;
revoke all on public.lin_nfe_compras from anon, authenticated;   -- leitura só pela lin_nfe_compras_ler (sem valores para o Estoque)

create or replace function public._lin_nfe_compras_imutavel() returns trigger language plpgsql as $$
begin
  -- única exceção: a própria importação fecha a linha uma vez (peças e itens), na mesma transação em que a criou
  if tg_op = 'UPDATE' and old.pecas = 0 and old.itens = '[]'::jsonb and new.chave = old.chave and new.criado_em = old.criado_em
     and new.loja_id is not distinct from old.loja_id and new.valor is not distinct from old.valor and new.origem = old.origem then
    return new;
  end if;
  raise exception 'A importação da NF-e não se altera nem se apaga';
end $$;
drop trigger if exists lin_nfe_compras_imutavel on public.lin_nfe_compras;
create trigger lin_nfe_compras_imutavel before update or delete on public.lin_nfe_compras
  for each row execute function public._lin_nfe_compras_imutavel();

alter table public.lin_movimentos add column if not exists nfe_compra_id bigint references public.lin_nfe_compras(id);

-- a nota lançada à mão em 08/12/2026 (dados tirados da própria auditoria, nada real neste arquivo)
insert into public.lin_nfe_compras (chave, numero, emitente, valor, loja_id, origem, pecas, itens, criado_por, criado_nome, criado_em)
select a.detalhes ->> 'chave', coalesce(a.detalhes ->> 'numero', ''), coalesce(a.detalhes ->> 'emitente', ''),
       (a.detalhes ->> 'valor')::numeric, (select id from public.lin_lojas where nome = a.detalhes ->> 'loja'), 'manual',
       coalesce((a.detalhes ->> 'pecas')::int, 0), coalesce(a.detalhes -> 'itens', '[]'), a.user_id, coalesce(a.nome, ''), a.quando
from public.auditoria a
where a.acao = 'linum_nfe_compra_importada' and coalesce(a.detalhes ->> 'chave', '') ~ '^[0-9]{44}$'
on conflict (chave) do nothing;

-- CNPJs da Linum = os emitentes da NFC-e (Ipanema e Gávea)
create or replace function public._lin_cnpjs() returns setof text language sql stable security definer set search_path = public as $$
  select cnpj from public.lin_nfce_config where coalesce(cnpj, '') <> '' $$;
revoke execute on function public._lin_cnpjs() from public, anon, authenticated;

-- leitura do XML do Buscador pela Dona e pelo Estoque: só NF-e (pasta <cnpj>/nfe/) de um CNPJ da Linum
create or replace function public.lin_nfe_xml_pode(p_nome text) returns boolean
language sql stable security definer set search_path = public as $$
  select split_part(p_nome, '/', 2) = 'nfe' and split_part(p_nome, '/', 1) in (select public._lin_cnpjs()) and public.lin_controla_estoque() $$;
revoke execute on function public.lin_nfe_xml_pode(text) from public, anon;
grant execute on function public.lin_nfe_xml_pode(text) to authenticated;

drop policy if exists lin_nfe_xml_ler on storage.objects;
create policy lin_nfe_xml_ler on storage.objects for select to authenticated
  using (bucket_id = 'nf-xml' and (select public.lin_nfe_xml_pode(name)));

-- notas do Buscador para importar (Dona/Estoque); valor só para a Dona
create or replace function public.lin_nfe_compras_ler() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_dono boolean := public.lin_eh_dono();
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque importa NF-e de compra'; end if;
  return jsonb_build_object(
    'buscador', coalesce((select jsonb_agg(jsonb_build_object('chave', n.chave, 'numero', n.numero, 'emitente', n.emit_nome, 'emit_doc', n.emit_cnpj,
        'data', (n.data_emissao at time zone 'America/Sao_Paulo')::date, 'valor', case when v_dono then n.valor end, 'situacao', n.situacao,
        'xml_path', n.xml_path, 'completo', n.completo, 'destino', n.cnpj_consulta,
        'rolos', exists (select 1 from public.lin_rolos r where r.nfe_chave = n.chave)) order by n.data_emissao desc)
      from public.nf_notas n
      where n.tipo = 'NFE' and n.papel = 'recebida' and n.cnpj_consulta in (select public._lin_cnpjs())), '[]'),
    'importadas', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'chave', c.chave, 'numero', c.numero, 'emitente', c.emitente,
        'data', c.data_emissao, 'valor', case when v_dono then c.valor end, 'loja', (select nome from public.lin_lojas where id = c.loja_id),
        'origem', c.origem, 'pecas', c.pecas, 'criado_nome', c.criado_nome, 'criado_em', c.criado_em,
        'itens', case when v_dono then c.itens else (select coalesce(jsonb_agg(i - 'custo'), '[]') from jsonb_array_elements(c.itens) i) end) order by c.criado_em desc)
      from public.lin_nfe_compras c), '[]'));
end $$;
revoke execute on function public.lin_nfe_compras_ler() from public, anon;
grant execute on function public.lin_nfe_compras_ler() to authenticated;

-- lê o XML: cabeçalho e itens com quantidade e valor (rateios já somados)
create or replace function public._lin_nfe_ler(p_xml text) returns jsonb
language plpgsql immutable set search_path = public as $$
declare d xml; ns text[] := array[array['n', 'http://www.portalfiscal.inf.br/nfe']]; det xml; v_itens jsonb := '[]';
        t text; vt numeric;
begin
  begin
    d := xmlparse(document regexp_replace(coalesce(p_xml, ''), '^﻿|^\s+', '', 'g'));
  exception when others then raise exception 'O arquivo não é um XML de NF-e válido';
  end;
  if (xpath('//n:infNFe', d, ns))[1] is null then raise exception 'Este XML não é de uma NF-e (não tem infNFe)'; end if;
  for det in select unnest(xpath('//n:infNFe/n:det', d, ns)) loop
    vt := 0;
    foreach t in array array['vProd', 'vFrete', 'vSeg', 'vOutro'] loop
      vt := vt + coalesce(((xpath('/n:det/n:prod/n:' || t || '/text()', det, ns))[1])::text::numeric, 0);
    end loop;
    vt := vt - coalesce(((xpath('/n:det/n:prod/n:vDesc/text()', det, ns))[1])::text::numeric, 0)
             + coalesce(((xpath('/n:det/n:imposto//n:IPI//n:vIPI/text()', det, ns))[1])::text::numeric, 0)
             + coalesce(((xpath('/n:det/n:imposto//n:vICMSST/text()', det, ns))[1])::text::numeric, 0);
    v_itens := v_itens || jsonb_build_object(
      'item', ((xpath('/n:det/@nItem', det, ns))[1])::text::int,
      'cprod', coalesce(((xpath('/n:det/n:prod/n:cProd/text()', det, ns))[1])::text, ''),
      'xprod', coalesce(((xpath('/n:det/n:prod/n:xProd/text()', det, ns))[1])::text, ''),
      'ncm', coalesce(((xpath('/n:det/n:prod/n:NCM/text()', det, ns))[1])::text, ''),
      'ucom', coalesce(((xpath('/n:det/n:prod/n:uCom/text()', det, ns))[1])::text, ''),
      'qcom', coalesce(((xpath('/n:det/n:prod/n:qCom/text()', det, ns))[1])::text::numeric, 0),
      'valor', round(vt, 2));
  end loop;
  return jsonb_build_object(
    'chave', regexp_replace(coalesce(((xpath('//n:infNFe/@Id', d, ns))[1])::text, ''), '\D', '', 'g'),
    'numero', coalesce(((xpath('//n:infNFe/n:ide/n:nNF/text()', d, ns))[1])::text, ''),
    'data', left(coalesce(((xpath('//n:infNFe/n:ide/n:dhEmi/text()', d, ns))[1])::text, ((xpath('//n:infNFe/n:ide/n:dEmi/text()', d, ns))[1])::text, ''), 10),
    'emitente', coalesce(((xpath('//n:infNFe/n:emit/n:xNome/text()', d, ns))[1])::text, ''),
    'emit_doc', coalesce(((xpath('//n:infNFe/n:emit/n:CNPJ/text()', d, ns))[1])::text, ((xpath('//n:infNFe/n:emit/n:CPF/text()', d, ns))[1])::text, ''),
    'destino', coalesce(((xpath('//n:infNFe/n:dest/n:CNPJ/text()', d, ns))[1])::text, ''),
    'valor', ((xpath('//n:infNFe/n:total/n:ICMSTot/n:vNF/text()', d, ns))[1])::text::numeric,
    'itens', v_itens);
end $$;
revoke execute on function public._lin_nfe_ler(text) from public, anon, authenticated;

-- importa a nota. p = {xml, origem 'buscador'|'arquivo', loja_id, fornecedor, itens: [{item, acao, ...}]}
--   acao 'variante': variante_id (peça e cor/tamanho que já existem)
--   acao 'produto' : produto_id + cor + tamanho (cor/tamanho novos de uma peça que já existe; se já existir, usa)
--   acao 'nova'    : referencia (vazia = provisória), descricao, categoria, classificacao_id (vazio = pelo NCM, se só uma), cor, tamanho
--   acao 'pular'   : não entra no estoque (ex.: frete, embalagem)
--   quantidade     : opcional; peças que entram (padrão = quantidade da nota, que tem de ser inteira)
--   atualizar_custo: peça existente; só a Dona troca um custo que já existe (peça sem custo recebe o da nota sempre)
create or replace function public.lin_nfe_compra_importar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare nf jsonb; v_chave text; v_loja uuid := nullif(p ->> 'loja_id', '')::uuid; v_dono boolean := public.lin_eh_dono();
        v_origem text := coalesce(nullif(p ->> 'origem', ''), 'arquivo'); v_forn text; v_id bigint; v_obs text;
        it jsonb; ni jsonb; v_acao text; v_q int; v_custo numeric; v_pid uuid; v_vid uuid; v_ref text; v_desc text;
        v_cls uuid; v_cor text; v_tam text; v_ficha text; v_novo boolean; v_res jsonb := '[]'; v_pecas int := 0; v_data date;
        v_custo_ant numeric; v_tem_ficha boolean;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque importa NF-e de compra'; end if;
  if v_origem not in ('buscador', 'arquivo') then raise exception 'Origem inválida'; end if;
  nf := public._lin_nfe_ler(p ->> 'xml');
  v_chave := nf ->> 'chave';
  if length(v_chave) <> 44 then raise exception 'Não achei a chave de 44 dígitos da nota no XML'; end if;
  if (nf ->> 'destino') not in (select public._lin_cnpjs()) then
    raise exception 'Esta nota não foi emitida para a Linum (destinatário %)', coalesce(nullif(nf ->> 'destino', ''), 'sem CNPJ');
  end if;
  if v_origem = 'buscador' and not exists (select 1 from public.nf_notas where chave = v_chave and tipo = 'NFE') then
    raise exception 'Nota não encontrada no Buscador de NF';
  end if;
  if exists (select 1 from public.nf_notas where chave = v_chave and situacao ilike 'cancel%') then raise exception 'Esta nota foi cancelada pelo fornecedor'; end if;
  perform pg_advisory_xact_lock(hashtext('lin_nfe_compra:' || v_chave));
  select format('nº %s em %s por %s', numero, to_char(criado_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY'), coalesce(nullif(criado_nome, ''), 'alguém'))
    into v_obs from public.lin_nfe_compras where chave = v_chave;
  if v_obs is not null then raise exception 'Esta nota já foi importada (importação %)', v_obs; end if;
  if exists (select 1 from public.lin_rolos where nfe_chave = v_chave) then
    raise exception 'Esta nota já foi importada como rolos de tecido na Produção';
  end if;
  if v_loja is null or not exists (select 1 from public.lin_lojas where id = v_loja) then raise exception 'Escolha a loja onde as peças entram'; end if;
  if jsonb_typeof(p -> 'itens') <> 'array' or jsonb_array_length(p -> 'itens') = 0 then raise exception 'Diga o que fazer com os itens da nota'; end if;
  v_forn := coalesce(nullif(trim(p ->> 'fornecedor'), ''), nf ->> 'emitente');
  v_data := nullif(nf ->> 'data', '')::date;
  v_obs := format('Compra NF-e %s de %s – %s (chave %s)', nf ->> 'numero', coalesce(to_char(v_data, 'DD/MM/YYYY'), '?'), v_forn, v_chave);

  insert into public.lin_nfe_compras (chave, numero, emitente, emit_doc, data_emissao, valor, loja_id, origem, criado_por, criado_nome)
  values (v_chave, nf ->> 'numero', nf ->> 'emitente', nf ->> 'emit_doc', v_data, (nf ->> 'valor')::numeric, v_loja, v_origem, auth.uid(), public._lin_nome())
  returning id into v_id;
  perform set_config('lin.preco_origem', 'NF-e de compra nº ' || (nf ->> 'numero'), true);

  for ni in select * from jsonb_array_elements(nf -> 'itens') loop
    select x into it from jsonb_array_elements(p -> 'itens') x where (x ->> 'item')::int = (ni ->> 'item')::int limit 1;
    if it is null then raise exception 'Item % da nota (%): diga o que fazer com ele', ni ->> 'item', ni ->> 'xprod'; end if;
    v_acao := it ->> 'acao';
    if v_acao = 'pular' then
      v_res := v_res || jsonb_build_object('item', (ni ->> 'item')::int, 'xprod', ni ->> 'xprod', 'acao', 'pular'); continue;
    end if;
    if v_acao not in ('variante', 'produto', 'nova') then raise exception 'Item %: ação inválida', ni ->> 'item'; end if;
    if nullif(it ->> 'quantidade', '') is not null then
      v_q := (it ->> 'quantidade')::int;
    elsif (ni ->> 'qcom')::numeric = trunc((ni ->> 'qcom')::numeric) then
      v_q := (ni ->> 'qcom')::numeric::int;
    else raise exception 'Item % (%): a quantidade da nota (%) não é inteira; informe quantas peças entram', ni ->> 'item', ni ->> 'xprod', ni ->> 'qcom';
    end if;
    if coalesce(v_q, 0) <= 0 or v_q > 10000 then raise exception 'Item %: quantidade de peças inválida', ni ->> 'item'; end if;
    v_custo := round((ni ->> 'valor')::numeric / v_q, 2);
    v_cor := nullif(trim(it ->> 'cor'), ''); v_tam := nullif(trim(it ->> 'tamanho'), ''); v_novo := false; v_vid := null; v_pid := null;

    if v_acao = 'variante' then
      select v.id, v.produto_id into v_vid, v_pid from public.lin_variantes v where v.id = nullif(it ->> 'variante_id', '')::uuid;
      if v_vid is null then raise exception 'Item %: cor/tamanho da peça não encontrado', ni ->> 'item'; end if;
    elsif v_acao = 'produto' then
      select id into v_pid from public.lin_produtos where id = nullif(it ->> 'produto_id', '')::uuid;
      if v_pid is null then raise exception 'Item %: peça não encontrada', ni ->> 'item'; end if;
    else   -- peça nova
      v_ref := nullif(trim(it ->> 'referencia'), ''); v_desc := nullif(trim(it ->> 'descricao'), '');
      if v_desc is null then raise exception 'Item %: informe o nome da peça nova', ni ->> 'item'; end if;
      if v_ref is null then v_ref := public._lin_ref_provisoria(); end if;
      if exists (select 1 from public.lin_produtos where lower(referencia) = lower(v_ref)) then
        raise exception 'Item %: já existe uma peça com a referência % (escolha "peça que já existe")', ni ->> 'item', v_ref;
      end if;
      v_cls := nullif(it ->> 'classificacao_id', '')::uuid;
      if v_cls is null and (ni ->> 'ncm') ~ '^[0-9]{8}$' then
        select min(id::text)::uuid into v_cls from public.lin_classificacoes where ativo and ncm = ni ->> 'ncm' having count(*) = 1;
      elsif v_cls is not null and not exists (select 1 from public.lin_classificacoes where id = v_cls and ativo) then
        raise exception 'Item %: classificação tributária inválida', ni ->> 'item';
      end if;
      insert into public.lin_produtos (referencia, descricao, categoria, fornecedor, preco_custo, preco_venda, classificacao_id, ativo)
      values (v_ref, v_desc, nullif(trim(it ->> 'categoria'), ''), v_forn, v_custo, 0, v_cls, true) returning id into v_pid;
      v_novo := true;
      perform public._lin_auditar('linum_produto_criado', null, jsonb_build_object('produto_id', v_pid, 'referencia', v_ref, 'descricao', v_desc,
        'pela_nfe_compra', nf ->> 'numero', 'chave', v_chave) || case when v_dono then jsonb_build_object('preco_custo', v_custo) else '{}' end);
    end if;

    if v_vid is null then   -- cor/tamanho (peça nova ou cor/tamanho novo)
      v_cor := coalesce(v_cor, 'Única'); v_tam := coalesce(v_tam, 'Único');
      if v_cor like '%,%' or v_tam like '%,%' then raise exception 'Item %: uma cor e um tamanho por item', ni ->> 'item'; end if;
      select id into v_vid from public.lin_variantes where produto_id = v_pid and lower(cor) = lower(v_cor) and lower(tamanho) = lower(v_tam) and edicao = '';
      if v_vid is null then
        insert into public.lin_variantes (produto_id, cor, tamanho, edicao, ativo) values (v_pid, v_cor, v_tam, '', true) returning id into v_vid;
      elsif not v_novo then
        update public.lin_variantes set ativo = true where id = v_vid and not ativo;
      end if;
    end if;

    -- custo da peça existente: a Dona escolhe trocar; sem custo, recebe o da nota
    if not v_novo then
      select coalesce(v.preco_custo, p2.preco_custo) into v_custo_ant from public.lin_variantes v join public.lin_produtos p2 on p2.id = v.produto_id where v.id = v_vid;
      if coalesce(v_custo_ant, 0) = 0 or (v_dono and coalesce((it ->> 'atualizar_custo')::boolean, false) and v_custo_ant <> v_custo) then
        if (select preco_custo from public.lin_variantes where id = v_vid) is not null then
          update public.lin_variantes set preco_custo = v_custo where id = v_vid;
        else
          update public.lin_produtos set preco_custo = v_custo where id = v_pid;
        end if;
        perform public._lin_auditar('linum_produto_alterado', v_vid, jsonb_build_object('pela_nfe_compra', nf ->> 'numero', 'chave', v_chave)
          || case when v_dono then jsonb_build_object('antes', jsonb_build_object('preco_custo', v_custo_ant), 'depois', jsonb_build_object('preco_custo', v_custo)) else '{}' end);
      end if;
    end if;

    -- ficha de custo: peça nova, ou peça que ainda não tem ficha (como a da NF-e 12822912)
    select exists (select 1 from public.lin_custos c where c.produto_id = v_pid
                   or (c.produto_id is null and lower(c.referencia) = lower((select referencia from public.lin_produtos where id = v_pid)))) into v_tem_ficha;
    if not v_tem_ficha then
      select referencia, descricao into v_ref, v_desc from public.lin_produtos where id = v_pid;
      v_ficha := v_ref;
      if exists (select 1 from public.lin_custos where ficha = v_ficha) then v_ficha := v_ref || ' (NF ' || (nf ->> 'numero') || ')'; end if;
      insert into public.lin_custos (ficha, produto_id, referencia, descricao, materia, qtd, mp_metro, gasto, venda, observacoes, criado_nome, atualizado_nome)
      values (v_ficha, v_pid, v_ref, v_desc, 'Comprado pronto (revenda)', v_q, v_custo, 1,
              nullif((select preco_venda from public.lin_produtos where id = v_pid), 0),
              format('Custo = valor unitário da NF-e %s de %s – %s (chave %s), com frete, seguro, outras despesas, IPI e ST menos o desconto. Matéria-prima por peça = preço de compra (gasto 1). Preço de venda a definir pela Dona.',
                     nf ->> 'numero', coalesce(to_char(v_data, 'DD/MM/YYYY'), '?'), v_forn, v_chave),
              public._lin_nome(), public._lin_nome());
    end if;

    insert into public.lin_estoque (variante_id, loja_id, quantidade) values (v_vid, v_loja, v_q)
    on conflict (variante_id, loja_id) do update set quantidade = lin_estoque.quantidade + excluded.quantidade, atualizado_em = now();
    insert into public.lin_movimentos (variante_id, loja_id, tipo, quantidade, data, observacao, criado_por, criado_nome, nfe_compra_id)
    values (v_vid, v_loja, 'entrada', v_q, (now() at time zone 'America/Sao_Paulo')::date, v_obs, auth.uid(), public._lin_nome(), v_id);
    v_pecas := v_pecas + v_q;
    v_res := v_res || jsonb_build_object('item', (ni ->> 'item')::int, 'xprod', ni ->> 'xprod', 'acao', v_acao, 'nova', v_novo,
      'produto_id', v_pid, 'variante_id', v_vid, 'referencia', (select referencia from public.lin_produtos where id = v_pid),
      'quantidade', v_q, 'custo', v_custo, 'ficha', not v_tem_ficha);
  end loop;

  if v_pecas = 0 then raise exception 'Nenhum item da nota entra no estoque'; end if;
  update public.lin_nfe_compras set pecas = v_pecas, itens = v_res where id = v_id;
  perform public.auditar('linum_nfe_compra_importada', null, jsonb_build_object('id', v_id, 'chave', v_chave, 'numero', nf ->> 'numero',
    'emitente', nf ->> 'emitente', 'fornecedor', v_forn, 'loja', public._lin_loja(v_loja), 'origem', v_origem, 'pecas', v_pecas,
    'papel_linum', public.lin_papel(),
    'itens', case when v_dono then v_res else (select coalesce(jsonb_agg(i - 'custo'), '[]') from jsonb_array_elements(v_res) i) end)
    || case when v_dono then jsonb_build_object('valor', (nf ->> 'valor')::numeric) else '{}' end);
  return jsonb_build_object('id', v_id, 'numero', nf ->> 'numero', 'pecas', v_pecas,
    'itens', case when v_dono then v_res else (select coalesce(jsonb_agg(i - 'custo'), '[]') from jsonb_array_elements(v_res) i) end);
end $$;
revoke execute on function public.lin_nfe_compra_importar(jsonb) from public, anon;
grant execute on function public.lin_nfe_compra_importar(jsonb) to authenticated;

-- prévia para a tela: o servidor lê o XML (mesma conta da importação) e diz o que já existe
create or replace function public.lin_nfe_compra_previa(p_xml text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare nf jsonb; v_dono boolean := public.lin_eh_dono(); v_ja text;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque importa NF-e de compra'; end if;
  nf := public._lin_nfe_ler(p_xml);
  select format('nº %s em %s por %s', numero, to_char(criado_em at time zone 'America/Sao_Paulo', 'DD/MM/YYYY'), coalesce(nullif(criado_nome, ''), 'alguém'))
    into v_ja from public.lin_nfe_compras where chave = nf ->> 'chave';
  return nf || jsonb_build_object(
    'para_linum', (nf ->> 'destino') in (select public._lin_cnpjs()),
    'ja_importada', v_ja,
    'rolos', exists (select 1 from public.lin_rolos where nfe_chave = nf ->> 'chave'),
    'valor', case when v_dono then (nf ->> 'valor')::numeric end,
    'itens', (select coalesce(jsonb_agg(case when v_dono then i else i - 'valor' end || jsonb_build_object(
        'custo', case when v_dono and (i ->> 'qcom')::numeric > 0 then round((i ->> 'valor')::numeric / (i ->> 'qcom')::numeric, 2) end,
        'produto_id', (select id from public.lin_produtos where lower(referencia) = lower(nullif(trim(i ->> 'cprod'), '')) limit 1),
        'classificacoes', (select coalesce(jsonb_agg(c.id), '[]') from public.lin_classificacoes c where c.ativo and c.ncm = i ->> 'ncm'))
      order by (i ->> 'item')::int), '[]') from jsonb_array_elements(nf -> 'itens') i));
end $$;
revoke execute on function public.lin_nfe_compra_previa(text) from public, anon;
grant execute on function public.lin_nfe_compra_previa(text) to authenticated;
