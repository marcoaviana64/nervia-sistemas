-- Sistema Linum 3.12 — Contagem de estoque: atualizar o estoque de UMA peça pela contagem (pedido do Marco em 15/12/2026:
-- "a possibilidade de salvar a contagem atualizando o estoque somente de uma peça e na hora que salvar o sistema deve
-- verificar alterações e informar").
-- Para cada cor/tamanho contado da peça: estoque certo AGORA = contado + o que entrou e saiu DEPOIS da hora da contagem
-- (vendas, transferências, malinhas…; os ajustes feitos por esta mesma contagem não entram). A tela mostra antes (prévia)
-- o que mudou depois da contagem e o que fica; ao confirmar, o servidor confere que o estoque não mudou desde a prévia e
-- grava um AJUSTE por cor/tamanho (movimento 'ajuste' com a contagem), tudo numa transação, com auditoria.
-- Só acrescenta: colunas novas (vazias), funções novas; nenhum dado existente muda.

alter table public.lin_contagem_itens add column if not exists ajustado_em timestamptz;
alter table public.lin_contagem_itens add column if not exists ajuste_antes int;
alter table public.lin_contagem_itens add column if not exists ajuste_depois int;
alter table public.lin_movimentos add column if not exists contagem_id bigint references public.lin_contagens(id);

-- cor/tamanho contados da peça nesta contagem, com o que mudou depois e o estoque que deve ficar
create or replace function public._lin_contagem_peca(p_id bigint, p_produto uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x order by x ->> 'edicao', x ->> 'cor', x ->> 'tamanho'), '[]') from (
    select jsonb_build_object('variante_id', i.variante_id, 'cor', v.cor, 'tamanho', v.tamanho, 'edicao', v.edicao,
      'contado', i.contado, 'contado_em', i.contado_em, 'sistema', i.sistema, 'ajustado_em', i.ajustado_em,
      'atual', coalesce(e.quantidade, 0), 'depois', coalesce(d.soma, 0), 'movs', coalesce(d.movs, '[]'),
      'alvo', greatest(i.contado + coalesce(d.soma, 0), 0), 'negativo', i.contado + coalesce(d.soma, 0) < 0) x
    from public.lin_contagem_itens i
    join public.lin_contagens c on c.id = i.contagem_id
    join public.lin_variantes v on v.id = i.variante_id
    left join public.lin_estoque e on e.variante_id = i.variante_id and e.loja_id = c.loja_id
    left join lateral (
      select sum(public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, c.loja_id))::int soma,
             jsonb_agg(jsonb_build_object('tipo', m.tipo, 'efeito', public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, c.loja_id),
               'criado_em', m.criado_em, 'observacao', m.observacao) order by m.criado_em) movs
      from public.lin_movimentos m
      where m.variante_id = i.variante_id and m.criado_em > i.contado_em and (m.loja_id = c.loja_id or m.loja_destino_id = c.loja_id)
        and m.contagem_id is distinct from p_id
        and public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, c.loja_id) <> 0) d on true
    where i.contagem_id = p_id and v.produto_id = p_produto) t(x) $$;
revoke execute on function public._lin_contagem_peca(bigint, uuid) from public, anon, authenticated;

create or replace function public.lin_contagem_ajuste_previa(p_id bigint, p_produto uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c record;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  select * into c from public.lin_contagens where id = p_id;
  if c.id is null then raise exception 'Contagem não encontrada'; end if;
  return jsonb_build_object('contagem', p_id, 'aberta', c.situacao = 'aberta', 'itens', public._lin_contagem_peca(p_id, p_produto));
end $$;

-- p_conferido = {variante_id: estoque que a tela mostrou na prévia}; se mudou, recusa (a pessoa confere de novo)
create or replace function public.lin_contagem_ajustar(p_id bigint, p_produto uuid, p_conferido jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; it jsonb; v_vid uuid; v_atual int; v_alvo int; v_obs text; v_res jsonb := '[]'; n_aj int := 0;
        v_ref text; v_mud text := '';
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  select * into c from public.lin_contagens where id = p_id for update;
  if c.id is null then raise exception 'Contagem não encontrada'; end if;
  if c.situacao <> 'aberta' then raise exception 'A contagem nº % já foi encerrada', p_id; end if;
  select referencia into v_ref from public.lin_produtos where id = p_produto;
  if not found then raise exception 'Peça não encontrada'; end if;
  -- trava o estoque das cores/tamanhos da peça na loja antes de conferir
  perform 1 from public.lin_estoque e join public.lin_variantes v on v.id = e.variante_id
    where v.produto_id = p_produto and e.loja_id = c.loja_id for update of e;
  for it in select * from jsonb_array_elements(public._lin_contagem_peca(p_id, p_produto)) loop
    v_vid := (it ->> 'variante_id')::uuid; v_atual := (it ->> 'atual')::int; v_alvo := (it ->> 'alvo')::int;
    if p_conferido ? v_vid::text and (p_conferido ->> v_vid::text)::int is distinct from v_atual then
      v_mud := v_mud || format('%s · %s: era %s, agora %s; ', it ->> 'cor', it ->> 'tamanho', p_conferido ->> v_vid::text, v_atual);
    end if;
  end loop;
  if v_mud <> '' then raise exception 'O estoque desta peça mudou enquanto você conferia (%). Confira de novo antes de atualizar.', rtrim(v_mud, '; '); end if;
  if jsonb_array_length(public._lin_contagem_peca(p_id, p_produto)) = 0 then raise exception 'Nenhuma cor/tamanho desta peça foi contado e salvo nesta contagem'; end if;

  for it in select * from jsonb_array_elements(public._lin_contagem_peca(p_id, p_produto)) loop
    v_vid := (it ->> 'variante_id')::uuid; v_atual := (it ->> 'atual')::int; v_alvo := (it ->> 'alvo')::int;
    if v_alvo <> v_atual then
      v_obs := format('Contagem nº %s (%s): contado %s em %s%s. Ajuste de %s para %s',
        p_id, public._lin_loja(c.loja_id), it ->> 'contado', to_char((it ->> 'contado_em')::timestamptz at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'),
        case when (it ->> 'depois')::int <> 0 then format('; depois da contagem %s%s', case when (it ->> 'depois')::int > 0 then '+' else '' end, it ->> 'depois') else '' end,
        v_atual, v_alvo);
      insert into public.lin_estoque (variante_id, loja_id, quantidade) values (v_vid, c.loja_id, v_alvo)
      on conflict (variante_id, loja_id) do update set quantidade = excluded.quantidade, atualizado_em = now();
      insert into public.lin_movimentos (variante_id, loja_id, tipo, quantidade, antes, depois, data, observacao, criado_por, criado_nome, contagem_id)
      values (v_vid, c.loja_id, 'ajuste', abs(v_alvo - v_atual), v_atual, v_alvo, (now() at time zone 'America/Sao_Paulo')::date, v_obs,
              auth.uid(), public._lin_nome(), p_id);
      n_aj := n_aj + 1;
    end if;
    update public.lin_contagem_itens set ajustado_em = now(), ajuste_antes = v_atual, ajuste_depois = v_alvo
      where contagem_id = p_id and variante_id = v_vid;
    v_res := v_res || jsonb_build_object('cor', it ->> 'cor', 'tamanho', it ->> 'tamanho', 'edicao', it ->> 'edicao', 'contado', (it ->> 'contado')::int,
      'depois', (it ->> 'depois')::int, 'antes', v_atual, 'fica', v_alvo);
  end loop;
  perform public.auditar('linum_contagem_ajustada', null, jsonb_build_object('contagem', p_id, 'loja', public._lin_loja(c.loja_id),
    'produto_id', p_produto, 'referencia', v_ref, 'ajustes', n_aj, 'itens', v_res, 'papel_linum', public.lin_papel()));
  return jsonb_build_object('ajustes', n_aj, 'itens', v_res);
end $$;

-- o que mudou depois da contagem, sem os ajustes feitos pela própria contagem
create or replace function public.lin_contagem_depois(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_loja uuid;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  select loja_id into v_loja from public.lin_contagens where id = p_id;
  if v_loja is null then raise exception 'Contagem não encontrada'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('variante_id', m.variante_id, 'tipo', m.tipo,
      'efeito', public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, v_loja),
      'criado_em', m.criado_em, 'observacao', m.observacao) order by m.criado_em)
    from public.lin_contagem_itens i join public.lin_movimentos m on m.variante_id = i.variante_id and m.criado_em > i.contado_em
      and (m.loja_id = v_loja or m.loja_destino_id = v_loja) and m.contagem_id is distinct from p_id
    where i.contagem_id = p_id and public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, v_loja) <> 0), '[]');
end $$;

revoke execute on function public.lin_contagem_ajuste_previa(bigint, uuid), public.lin_contagem_ajustar(bigint, uuid, jsonb) from public, anon;
grant execute on function public.lin_contagem_ajuste_previa(bigint, uuid), public.lin_contagem_ajustar(bigint, uuid, jsonb) to authenticated;
