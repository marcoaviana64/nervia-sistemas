-- Sistema Linum — GRAVA a classificação tributária sugerida por ferramentas/linum_ncm_sugestao.sql (mesma regra).
-- Rodar SÓ depois da aprovação do Marco, pelo SQL do Supabase, numa transação; antes: select public.lin_copia_fazer('antes do NCM');
-- Não mexe em peça que já tem classificação nem nas que ficaram sem sugestão ou fora da tabela (casacos: decidir antes).
-- Auditoria: uma linha linum_ncm_carga com a lista (referência → NCM).
begin;
create temp table ncm_sug on commit drop as
with p as (
  select p.id, p.referencia, p.descricao, coalesce(p.categoria, '') cat, coalesce(p.tecido, '') tec,
         lower(translate(coalesce(p.categoria, '') || ' ' || p.descricao, 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')) t,
         lower(translate(coalesce(p.tecido, ''), 'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ', 'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')) m
  from public.lin_produtos p where p.classificacao_id is null
), s as (
  select p.*,
    case
      when t ~ '\m(colar|brinco|pulseira)' then case when t ~ 'metal' then 521 else 522 end
      when t ~ '\m(echarpe|canga|lenco|xale)' then 505
      when t ~ '\m(jardineira)' then 123
      when t ~ '\mmacacao' then 173
      when t ~ '\mconjunto' then 183
      when t ~ '\mcolete' then 163
      when t ~ '\mkimono' then 153
      when t ~ '\m(blazer|casaqueto)' then 143
      when t ~ '\m(casaco|casaquinho|jaqueta|parka|sobretudo)' then -1          -- casacos: posição 6202, fora da tabela
      when t ~ '\mmasculina\M' and t ~ '\mcamisa' then 303
      when t ~ '\mmalha|menegote|batik' and t ~ 'tricot|trico' then 251
      when t ~ '\mmalha|menegote' then case when m ~ 'viscose|elastano|poliester' then 232 else 231 end
      when t ~ '\m(vestido|kaftan|kftan)' then 103
      when t ~ '\msaia' then 113
      when t ~ '\m(calca|short|shorts|bermuda|pantalona|pantacourt)' then 123
      when t ~ '\m(blusa|bata|camisa|camisao|regata|croped|chemise|nervur)' then 133
      else null end as base
  from p
), r as (
  select s.*,
    case when base in (101,102,103,111,112,113,121,122,123,131,132,133,141,142,143,151,152,153,161,162,163,171,172,173,181,182,183,301,302,303)
              and (m ~ 'algodao|tricoline|sarja') and m !~ 'linho' then base - 2
         else base end as ordem_sug,
    concat_ws('; ',
      case when tec = '' then 'tecido vazio (assumido linho)' end,
      case when m ~ 'blend' then 'blend: confirmar a fibra que predomina' end,
      case when m ~ 'sarja' and m !~ 'algodao' then 'sarja assumida de algodão' end,
      case when base = -1 then 'casaco/jaqueta/parka/sobretudo: a tabela não tem (sugestão 6202.90.00, conferir com o contador)' end,
      case when base = 173 then 'macacão inteiro (6211.49); se for de alça, é 6204.69' end,
      case when base = 505 and t ~ 'canga' then 'canga tratada como lenço/xale' end,
      case when base is null then 'sem sugestão' end) as obs
  from s
)
select r.id, r.referencia, c.id as classificacao_id, c.ncm from r join public.lin_classificacoes c on c.ordem = r.ordem_sug;
update public.lin_produtos p set classificacao_id = s.classificacao_id from ncm_sug s where s.id = p.id and p.classificacao_id is null;
select public.auditar('linum_ncm_carga', null, jsonb_build_object('pecas', (select count(*) from ncm_sug),
  'lista', (select jsonb_object_agg(referencia, ncm) from ncm_sug), 'origem', 'ferramentas/linum_ncm_aplicar.sql (aprovado pelo Marco)'));
select count(*) as gravadas from ncm_sug;
commit;
