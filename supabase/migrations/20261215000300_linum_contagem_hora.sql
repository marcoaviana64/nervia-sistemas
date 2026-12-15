-- Sistema Linum 3.11 — Contagem de estoque com a hora de cada peça (pedido do Marco em 15/12/2026).
-- A estoquista conta com as lojas abertas: entre contar a peça e digitar, a loja pode ter vendido. Agora cada cor/tamanho
-- guarda a HORA EM QUE FOI CONTADO (anotada na folha, ao lado da peça) e o número do sistema de comparação é o estoque
-- DAQUELA HORA: estoque atual − efeito das movimentações registradas depois (mesma conta do mvEfeito da tela de
-- Movimentações). A tela mostra o que mudou depois da contagem ("vendeu 1 às 14h05").
-- Só acrescenta: coluna nova (os itens já digitados ficam com a hora da digitação), funções novas, lin_contagem_salvar recriada.

alter table public.lin_contagem_itens add column if not exists contado_em timestamptz;
alter table public.lin_contagem_itens disable trigger lin_contagem_itens_guarda;   -- só preenche a coluna nova
update public.lin_contagem_itens set contado_em = em where contado_em is null;
alter table public.lin_contagem_itens enable trigger lin_contagem_itens_guarda;
alter table public.lin_contagem_itens alter column contado_em set default now();
alter table public.lin_contagem_itens alter column contado_em set not null;

-- quanto uma movimentação mudou o estoque da loja (igual ao mvEfeito da tela)
create or replace function public._lin_mov_efeito(p_tipo text, p_q int, p_antes int, p_depois int, p_loja uuid, p_destino uuid, p_lj uuid)
returns int language sql immutable as $$
  select case
    when p_tipo = 'ajuste' then case when p_loja = p_lj then coalesce(p_depois, 0) - coalesce(p_antes, 0) else 0 end
    when p_tipo = 'transferencia' then (case when p_loja = p_lj then -p_q else 0 end) + (case when p_destino = p_lj then p_q else 0 end)
    when p_loja is distinct from p_lj then 0
    when p_tipo in ('saida', 'venda', 'transf_envio', 'benef_envio', 'brinde', 'cond_saida') then -p_q
    else p_q end $$;

-- estoque da variação na loja num instante = estoque atual − o que mudou depois
create or replace function public._lin_estoque_em(p_variante uuid, p_loja uuid, p_quando timestamptz) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select quantidade from public.lin_estoque where variante_id = p_variante and loja_id = p_loja), 0)
       - coalesce((select sum(public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, p_loja))
                   from public.lin_movimentos m where m.variante_id = p_variante and m.criado_em > p_quando
                     and (m.loja_id = p_loja or m.loja_destino_id = p_loja)), 0)::int $$;
revoke execute on function public._lin_estoque_em(uuid, uuid, timestamptz) from public, anon, authenticated;

-- [{variante_id, contado, contado_em}]; contado vazio = tira; contado_em vazio = agora (e o mesmo número sem hora não muda nada); não pode ser no futuro
-- nem antes do dia em que a contagem foi aberta
create or replace function public.lin_contagem_salvar(p_id bigint, p_itens jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; it jsonb; v_vid uuid; v_q int; n_grav int := 0; n_tir int := 0; v_txt text; v_em timestamptz;
        v_ini timestamptz; v_expl timestamptz;
begin
  if not public.lin_controla_estoque() then raise exception 'Somente o Dono ou o Estoque faz a contagem de estoque'; end if;
  select * into c from public.lin_contagens where id = p_id for update;
  if c.id is null then raise exception 'Contagem não encontrada'; end if;
  if c.situacao <> 'aberta' then raise exception 'A contagem nº % já foi encerrada', p_id; end if;
  if jsonb_typeof(p_itens) <> 'array' then raise exception 'Nada para gravar'; end if;
  if jsonb_array_length(p_itens) > 5000 then raise exception 'Grave no máximo 5.000 cores/tamanhos de uma vez'; end if;
  v_ini := ((c.criado_em at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  for it in select * from jsonb_array_elements(p_itens) loop
    v_vid := nullif(it ->> 'variante_id', '')::uuid;
    if v_vid is null or not exists (select 1 from public.lin_variantes where id = v_vid) then raise exception 'Cor/tamanho não encontrado'; end if;
    v_txt := nullif(trim(coalesce(it ->> 'contado', '')), '');
    if v_txt is null then
      delete from public.lin_contagem_itens where contagem_id = p_id and variante_id = v_vid;
      if found then n_tir := n_tir + 1; end if;
      continue;
    end if;
    if v_txt !~ '^\d{1,6}$' then raise exception 'Quantidade contada inválida: %', v_txt; end if;
    v_q := v_txt::int;
    begin
      v_expl := nullif(it ->> 'contado_em', '')::timestamptz;
    exception when others then raise exception 'Hora da contagem inválida: %', it ->> 'contado_em';
    end;
    v_em := coalesce(v_expl, now());
    if v_em > now() + interval '5 minutes' then
      raise exception 'A hora da contagem (%) ainda não chegou', to_char(v_em at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI');
    end if;
    if v_em < v_ini then
      raise exception 'A hora da contagem (%) é antes do dia em que a contagem foi aberta', to_char(v_em at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI');
    end if;
    insert into public.lin_contagem_itens (contagem_id, variante_id, contado, sistema, contado_em, por_id, por_nome)
    values (p_id, v_vid, v_q, public._lin_estoque_em(v_vid, c.loja_id, v_em), v_em, auth.uid(), public._lin_nome())
    on conflict (contagem_id, variante_id) do update set contado = excluded.contado, sistema = excluded.sistema, contado_em = excluded.contado_em,
      por_id = excluded.por_id, por_nome = excluded.por_nome, em = now()
      -- sem hora informada e mesmo número = nada muda; com hora informada, mudar só a hora regrava
      where lin_contagem_itens.contado is distinct from excluded.contado or (v_expl is not null and lin_contagem_itens.contado_em is distinct from excluded.contado_em);
    if found then n_grav := n_grav + 1; end if;
  end loop;
  if n_grav + n_tir > 0 then
    perform public.auditar('linum_contagem_digitada', null, jsonb_build_object('contagem', p_id, 'loja', public._lin_loja(c.loja_id),
      'gravados', n_grav, 'retirados', n_tir, 'papel_linum', public.lin_papel()));
  end if;
  return jsonb_build_object('gravados', n_grav, 'retirados', n_tir,
    'total', (select count(*) from public.lin_contagem_itens where contagem_id = p_id));
end $$;

-- o que mudou no estoque depois da hora de cada cor/tamanho contado (para explicar a diferença com o estoque de agora)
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
      and (m.loja_id = v_loja or m.loja_destino_id = v_loja)
    where i.contagem_id = p_id and public._lin_mov_efeito(m.tipo, m.quantidade, m.antes, m.depois, m.loja_id, m.loja_destino_id, v_loja) <> 0), '[]');
end $$;
revoke execute on function public.lin_contagem_depois(bigint) from public, anon;
grant execute on function public.lin_contagem_depois(bigint) to authenticated;
