-- Buscador de NF 1.11 e Painel de Notas 1.3: "leves" (pedido do Marco em 27/11/2026, feito em 01/12/2026).
-- Motivo: em 26/11/2026 uma empresa com ~800 NFS-e emitidas por dia (67.951 notas) travou o Buscador e o Painel
-- de todos, porque o navegador lia todas as notas. Agora:
--   * Painel: os totais vêm prontos do servidor (nf_painel_totais), de UMA empresa e do período escolhido;
--     a lista "Notas do filtro" vem em páginas (nf_painel_notas).
--   * Buscador: a lista vem em páginas e os números do topo vêm do servidor (nf_buscador_resumo).
--   * Opção por empresa "Guardar NFS-e emitidas" (padrão sim): com "não", a busca de NFS-e passa pelos documentos
--     mas não grava as notas em que a empresa é a prestadora (nem o XML). Só a equipe Nervia muda, com auditoria.
-- Nada muda nas notas que já existem.

alter table public.nf_empresas add column if not exists guardar_nfse_emitidas boolean not null default true;

create or replace function public.nf_guardar_emitidas(p_cnpj text, p_guardar boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_antes boolean;
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia altera esta opção.'; end if;
  if p_guardar is null then raise exception 'Informe sim ou não.'; end if;
  select guardar_nfse_emitidas into v_antes from public.nf_empresas where cnpj = p_cnpj for update;
  if not found then raise exception 'Empresa não cadastrada.'; end if;
  if v_antes is distinct from p_guardar then
    update public.nf_empresas set guardar_nfse_emitidas = p_guardar where cnpj = p_cnpj;
    perform public.auditar('nf_guardar_emitidas_alterado', p_cnpj,
      jsonb_build_object('antes', v_antes, 'depois', p_guardar));
  end if;
  return jsonb_build_object('cnpj', p_cnpj, 'guardar_nfse_emitidas', p_guardar);
end $$;
revoke execute on function public.nf_guardar_emitidas(text, boolean) from public, anon;
grant execute on function public.nf_guardar_emitidas(text, boolean) to authenticated;

-- ---------------------------------------------------------------- Painel de Notas: totais no servidor
-- Uma empresa, o período (dias de Brasília), mês de todos os anos (p_mes), tipo e canceladas.
-- grupos = [mês AAAA-MM, tipo, papel, documento da outra parte, nome da outra parte, notas, valor, último dia]
-- (outra parte = fornecedor nas recebidas, cliente nas emitidas). Notas sem data de emissão ficam de fora.
create or replace function public.nf_painel_totais(
  p_cnpj text, p_de date default null, p_ate date default null, p_mes int default null,
  p_tipo text default null, p_canceladas boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if p_cnpj is null or not public.nf_pode_ver(p_cnpj) then raise exception 'Sem acesso a esta empresa.'; end if;
  return jsonb_build_object(
    'anos', (select coalesce(jsonb_agg(a order by a desc), '[]'::jsonb) from (
       select distinct extract(year from n.data_emissao at time zone 'America/Sao_Paulo')::int a
         from public.nf_notas n where n.cnpj_consulta = p_cnpj and n.data_emissao is not null) x),
    'papeis', (select coalesce(jsonb_agg(p), '[]'::jsonb) from (
       select distinct n.papel p from public.nf_notas n where n.cnpj_consulta = p_cnpj) y),
    'grupos', (select coalesce(jsonb_agg(jsonb_build_array(g.mes, g.tipo, g.papel, g.doc, g.nome, g.qtd, g.total, g.ultima)), '[]'::jsonb) from (
       select to_char(x.d, 'YYYY-MM') mes, n.tipo, n.papel,
              case when n.papel = 'emitida' then n.dest_cnpj else n.emit_cnpj end doc,
              case when n.papel = 'emitida' then n.dest_nome else n.emit_nome end nome,
              count(*) qtd, sum(coalesce(n.valor, 0)) total, max(x.d) ultima
         from public.nf_notas n
         cross join lateral (select (n.data_emissao at time zone 'America/Sao_Paulo')::date d) x
        where n.cnpj_consulta = p_cnpj and n.data_emissao is not null
          and (p_de is null or x.d >= p_de) and (p_ate is null or x.d <= p_ate)
          and (p_mes is null or extract(month from x.d) = p_mes)
          and (p_tipo is null or n.tipo = p_tipo)
          and (coalesce(p_canceladas, false) or n.situacao <> 'Cancelada')
        group by 1, 2, 3, 4, 5) g));
end $$;
revoke execute on function public.nf_painel_totais(text, date, date, int, text, boolean) from public, anon;
grant execute on function public.nf_painel_totais(text, date, date, int, text, boolean) to authenticated;

-- notas do filtro, em páginas (até 1.000 por chamada); p_parte = documento (ou, sem documento, o nome) da outra parte
create or replace function public.nf_painel_notas(
  p_cnpj text, p_papel text, p_de date default null, p_ate date default null, p_mes int default null,
  p_tipo text default null, p_canceladas boolean default false, p_parte text default null,
  p_limite int default 100, p_desde int default 0)
returns table (id bigint, tipo text, numero text, chave text, doc text, nome text, dia date, valor numeric, situacao text)
language plpgsql stable security definer set search_path = public as $$
begin
  if p_cnpj is null or not public.nf_pode_ver(p_cnpj) then raise exception 'Sem acesso a esta empresa.'; end if;
  return query
    select n.id, n.tipo, n.numero, n.chave,
           case when n.papel = 'emitida' then n.dest_cnpj else n.emit_cnpj end,
           case when n.papel = 'emitida' then n.dest_nome else n.emit_nome end,
           x.d, n.valor, n.situacao
      from public.nf_notas n
      cross join lateral (select (n.data_emissao at time zone 'America/Sao_Paulo')::date d) x
     where n.cnpj_consulta = p_cnpj and n.data_emissao is not null and n.papel = p_papel
       and (p_de is null or x.d >= p_de) and (p_ate is null or x.d <= p_ate)
       and (p_mes is null or extract(month from x.d) = p_mes)
       and (p_tipo is null or n.tipo = p_tipo)
       and (coalesce(p_canceladas, false) or n.situacao <> 'Cancelada')
       and (p_parte is null or coalesce(nullif(case when n.papel = 'emitida' then n.dest_cnpj else n.emit_cnpj end, ''),
                                        nullif(case when n.papel = 'emitida' then n.dest_nome else n.emit_nome end, ''), '—') = p_parte)
     order by n.data_emissao desc, n.id desc
     limit least(greatest(coalesce(p_limite, 100), 1), 1000) offset greatest(coalesce(p_desde, 0), 0);
end $$;
revoke execute on function public.nf_painel_notas(text, text, date, date, int, text, boolean, text, int, int) from public, anon;
grant execute on function public.nf_painel_notas(text, text, date, date, int, text, boolean, text, int, int) to authenticated;

-- ---------------------------------------------------------------- Buscador: números do topo no servidor
-- Mesmos filtros da lista do Buscador (tipo, papel, situação, De/Até em Brasília, busca por texto).
create or replace function public.nf_buscador_resumo(
  p_cnpj text, p_tipo text default null, p_papel text default null, p_situacao text default null,
  p_de date default null, p_ate date default null, p_q text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_q text := nullif(trim(coalesce(p_q, '')), ''); v_so text; r record;
begin
  if p_cnpj is null or not public.nf_pode_ver(p_cnpj) then raise exception 'Sem acesso a esta empresa.'; end if;
  v_so := regexp_replace(coalesce(v_q, ''), '[./-]', '', 'g');
  select count(*) notas,
         coalesce(sum(n.valor) filter (where n.situacao <> 'Cancelada'), 0) total,
         count(*) filter (where n.tipo = 'NFE' and not n.completo and not n.manifestada and n.situacao <> 'Cancelada') pendentes
    into r
    from public.nf_notas n
   where n.cnpj_consulta = p_cnpj
     and (p_tipo is null or n.tipo = p_tipo) and (p_papel is null or n.papel = p_papel)
     and (p_situacao is null or n.situacao = p_situacao)
     and (p_de is null or n.data_emissao >= (p_de::timestamp at time zone 'America/Sao_Paulo'))
     and (p_ate is null or n.data_emissao < ((p_ate + 1)::timestamp at time zone 'America/Sao_Paulo'))
     and (v_q is null or n.emit_nome ilike '%' || v_q || '%' or n.emit_cnpj ilike '%' || v_so || '%'
          or n.chave ilike '%' || v_so || '%' or n.numero ilike '%' || v_q || '%');
  return jsonb_build_object('notas', r.notas, 'total', r.total, 'pendentes', r.pendentes);
end $$;
revoke execute on function public.nf_buscador_resumo(text, text, text, text, date, date, text) from public, anon;
grant execute on function public.nf_buscador_resumo(text, text, text, text, date, date, text) to authenticated;

-- descrição do Painel na Área do Cliente (só se ainda for a da 1.2)
update public.apps set descricao = 'Compras por fornecedor e vendas de serviços (NFS-e emitidas), mês a mês, uma empresa por vez, a partir das notas baixadas.'
where id = 'painel-nf' and descricao = 'Compras por fornecedor e vendas de serviços (NFS-e emitidas), mês a mês, a partir das notas baixadas.';
