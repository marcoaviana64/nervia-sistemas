-- NVSintonia 1.6 — gestão pela equipe Nervia (pedido do Marco em 08/12/2026: "pode fazer o portal de gerência do sintonia",
-- no mesmo modelo da gestão do NVAura 1.7).
-- * App "sintonia" na Área do Cliente (oculto na vitrine): só a equipe Nervia (eh_admin), com o login do ecossistema.
--   O NVSintonia em si continua em /sintonia/, com a chave, sem login do ecossistema.
-- * As tabelas sin_ continuam sem acesso pela tela; a gestão lê só pela sin_admin_painel (security definer + eh_admin).
-- * Nem a equipe Nervia vê quem respondeu ou avaliou quem, nem as notas de cada resposta: a resposta e a nota do encontro
--   não guardam autor (regra da 1.0). A gestão mostra totais, a nota geral dos encontros (a mesma que o mapa mostra) e o
--   nome que a própria pessoa pôs no perfil. Pendências por pessoa (respostas esperando o lote) NÃO aparecem: o próprio
--   dono não vê essa contagem, e ela ajudaria a descobrir quem acabou de responder.
-- * Moderação: bloquear uma pessoa (nome ofensivo, abuso), sempre com motivo e auditoria. Bloqueada: não usa o app (só
--   vê o aviso e pode apagar os dados), os convites dela não abrem, o QR dela não funciona e ela some do mapa.

alter table public.sin_pessoas
  add column bloqueado boolean not null default false,
  add column bloqueado_motivo text,
  add column bloqueado_em timestamptz;

-- id curto e estável para a gestão (não é o código do dia SN-XXXX nem o link de convite)
create or replace function public._sin_id_gestao(p_user uuid) returns text
language sql immutable as $$ select 'SN#' || upper(left(md5(p_user::text), 6)) $$;
revoke execute on function public._sin_id_gestao(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- regras da pessoa bloqueada
create or replace function public._sin_eu() returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v uuid := auth.uid(); p sin_pessoas;
begin
  if v is null then raise exception 'Entre no NVSintonia para continuar.'; end if;
  select * into p from sin_pessoas where user_id = v;
  if p.user_id is null then raise exception 'Crie o seu perfil do NVSintonia primeiro.'; end if;
  if p.bloqueado then raise exception 'Sua conta do NVSintonia está bloqueada pela equipe Nervia (%).', p.bloqueado_motivo; end if;
  return v;
end $$;
revoke execute on function public._sin_eu() from public, anon, authenticated;

create or replace function public.sin_perfil() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v uuid := auth.uid(); p sin_pessoas;
begin
  if v is null then return null; end if;
  select * into p from sin_pessoas where user_id = v;
  if p.user_id is null then return jsonb_build_object('existe', false, 'nome', (select nome from perfis where user_id = v)); end if;
  if p.bloqueado then
    return jsonb_build_object('existe', true, 'nome', p.nome, 'bloqueado', true, 'bloqueado_motivo', p.bloqueado_motivo);
  end if;
  return jsonb_build_object('existe', true, 'nome', p.nome, 'mapa_visivel', p.mapa_visivel, 'id_dia', public._sin_id_dia(v),
    'fichas', (select count(*) from sin_fichas where avaliador = v and expira > now()), 'bloqueado', false);
end $$;

-- a pessoa bloqueada continua podendo apagar os próprios dados
create or replace function public.sin_excluir_tudo() returns void
language plpgsql security definer set search_path = public as $$
declare v uuid := auth.uid();
begin
  if v is null then raise exception 'Entre no NVSintonia para continuar.'; end if;
  delete from sin_pessoas where user_id = v;
  perform public.auditar('sintonia_dados_excluidos', null, '{}'::jsonb);
end $$;

create or replace function public.sin_convite_ler(p_codigo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record;
begin
  select ci.nome as circulo, ci.gestor, es.modelo, es.rodada, p.nome as dono, p.bloqueado into c
  from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id join sin_pessoas p on p.user_id = es.dono
  where ci.codigo = p_codigo;
  if c.dono is null then raise exception 'Convite não encontrado: o link pode ter sido apagado.'; end if;
  if c.bloqueado then raise exception 'Este convite está indisponível no momento.'; end if;
  return jsonb_build_object('dono', c.dono, 'circulo', c.circulo, 'gestor', c.gestor, 'modelo', c.modelo,
    'eu_mesmo', exists (select 1 from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id where ci.codigo = p_codigo and es.dono = auth.uid()));
end $$;

create or replace function public.sin_responder(p_codigo text, p_marca text, p_notas smallint[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c record; v_marca text; v_min int; v_pend int;
begin
  perform public._sin_limite('responder', 30);
  select ci.id, ci.gestor, es.modelo, es.rodada, es.dono into c
  from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id where ci.codigo = p_codigo for update of ci;
  if c.id is null then raise exception 'Convite não encontrado: o link pode ter sido apagado.'; end if;
  if (select bloqueado from sin_pessoas where user_id = c.dono) then raise exception 'Este convite está indisponível no momento.'; end if;
  if c.dono = auth.uid() then raise exception 'Este convite é seu: a sua opinião entra pela autoavaliação.'; end if;
  if coalesce(length(p_marca), 0) not between 16 and 128 then raise exception 'Aparelho não identificado. Recarregue a página.'; end if;
  if not public._sin_notas_ok(c.modelo, p_notas) then raise exception 'Responda todos os itens.'; end if;
  v_marca := encode(sha256(convert_to(p_marca, 'UTF8')), 'hex');
  begin
    insert into sin_respondidos (circulo_id, rodada, marca) values (c.id, c.rodada, v_marca);
  exception when unique_violation then
    raise exception 'Você já respondeu este convite nesta rodada.';
  end;
  insert into sin_respostas (circulo_id, rodada, notas) values (c.id, c.rodada, p_notas);
  -- lote: só libera quando juntam o mínimo de respostas novas
  v_min := public._sin_min(c.modelo, c.gestor);
  select count(*) into v_pend from sin_respostas where circulo_id = c.id and rodada = c.rodada and not liberada;
  if v_pend >= v_min then
    update sin_respostas set liberada = true where circulo_id = c.id and rodada = c.rodada and not liberada;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.sin_qr_usar(p_codigo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v uuid := public._sin_eu(); q sin_qr; v_par text; outro text;
begin
  perform public._sin_limite('qr', 20);
  select * into q from sin_qr where codigo = upper(trim(coalesce(p_codigo, ''))) for update;
  if q.codigo is null or q.expira < now() then raise exception 'Código inválido ou vencido. Peça para a pessoa mostrar o QR de novo.'; end if;
  if q.dono = v then raise exception 'Este é o seu próprio código.'; end if;
  if (select bloqueado from sin_pessoas where user_id = q.dono) then raise exception 'Este código está indisponível no momento.'; end if;
  delete from sin_qr where codigo = q.codigo;
  select nome into outro from sin_pessoas where user_id = q.dono;
  v_par := encode(sha256(convert_to(least(v::text, q.dono::text) || greatest(v::text, q.dono::text), 'UTF8')), 'hex');
  if exists (select 1 from sin_pares where par = v_par and dia > public._sin_hoje() - 30) then
    return jsonb_build_object('ok', false, 'mensagem', format('Você e %s já se avaliaram nos últimos 30 dias. Cada dupla avalia uma vez por mês.', outro));
  end if;
  insert into sin_pares (par, dia) values (v_par, public._sin_hoje()) on conflict (par) do update set dia = excluded.dia;
  insert into sin_fichas (avaliador, alvo) values (v, q.dono), (q.dono, v);
  return jsonb_build_object('ok', true, 'nome', outro);
end $$;

-- fichas de encontro: quem foi bloqueado não aparece para ser avaliado
create or replace function public.sin_fichas() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v uuid := public._sin_eu();
begin
  delete from sin_fichas where expira < now();
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'nome', p.nome, 'expira', f.expira) order by f.expira)
    from sin_fichas f join sin_pessoas p on p.user_id = f.alvo where f.avaliador = v and not p.bloqueado), '[]'::jsonb);
end $$;

create or replace function public.sin_avaliar(p_ficha bigint, p_notas smallint[]) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v uuid := public._sin_eu(); f sin_fichas; v_pend int;
begin
  select * into f from sin_fichas where id = p_ficha and avaliador = v and expira > now() for update;
  if f.id is null then raise exception 'Este encontro não está mais disponível para avaliar (o prazo é de 48 horas).'; end if;
  if (select bloqueado from sin_pessoas where user_id = f.alvo) then raise exception 'Este encontro não está mais disponível para avaliar.'; end if;
  if not public._sin_notas_ok('p', p_notas) then raise exception 'Responda todos os itens.'; end if;
  delete from sin_fichas where id = f.id;
  insert into sin_enc_notas (alvo, notas) values (f.alvo, p_notas);
  select count(*) into v_pend from sin_enc_notas where alvo = f.alvo and not liberada;
  if v_pend >= 5 then update sin_enc_notas set liberada = true where alvo = f.alvo and not liberada; end if;
  return jsonb_build_object('ok', true);
end $$;

-- mapa: pessoa bloqueada não aparece
create or replace function public.sin_mapa(p_lat numeric, p_lon numeric, p_raio int default 300) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v uuid := public._sin_eu(); la numeric := round(p_lat, 3); lo numeric := round(p_lon, 3); r int := least(greatest(coalesce(p_raio, 300), 100), 1000);
  kx numeric; ky numeric := 110540;
begin
  if not (select mapa_visivel from sin_pessoas where user_id = v) then raise exception 'Ligue "Visível no mapa" para ver quem está por perto: quem vê também aparece.'; end if;
  if p_lat is null or p_lon is null or abs(p_lat) > 90 or abs(p_lon) > 180 then raise exception 'Localização inválida.'; end if;
  kx := 111320 * cos(radians(la));
  delete from sin_posicoes where em < now() - interval '30 minutes';
  insert into sin_posicoes (user_id, lat, lon) values (v, la, lo)
  on conflict (user_id) do update set lat = excluded.lat, lon = excluded.lon, em = now();
  return jsonb_build_object('eu', public._sin_id_dia(v), 'raio', r, 'pessoas', coalesce((
    select jsonb_agg(jsonb_build_object('id', public._sin_id_dia(x.user_id), 'dx', x.dx, 'dy', x.dy,
             'dist', greatest(100, round(sqrt(x.dx ^ 2 + x.dy ^ 2) / 100) * 100), 'nota', public._sin_nota(x.user_id))
           order by x.dx ^ 2 + x.dy ^ 2)
    from (select ps.user_id, round((ps.lon - lo) * kx) as dx, round((ps.lat - la) * ky) as dy
          from sin_posicoes ps join sin_pessoas pe on pe.user_id = ps.user_id
          where ps.user_id <> v and pe.mapa_visivel and not pe.bloqueado and ps.em > now() - interval '30 minutes') x
    where sqrt(x.dx ^ 2 + x.dy ^ 2) <= r), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------- painel da gestão (só equipe Nervia)
create or replace function public.sin_admin_painel(p_dias int default 30) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare dias int := least(greatest(coalesce(p_dias, 30), 1), 365); hoje date := public._sin_hoje(); de date;
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia.'; end if;
  de := hoje - (dias - 1);
  return jsonb_build_object(
    'dias', dias, 'de', de, 'hoje', hoje,
    'pessoas', jsonb_build_object(
      'total', (select count(*) from sin_pessoas),
      'novas', (select count(*) from sin_pessoas where (criado_em at time zone 'America/Sao_Paulo')::date >= de),
      'por_chave', (select count(*) from sin_pessoas p join auth.users u on u.id = p.user_id where u.email like 's-%@sintonia.nervia.com.br'),
      'ativas', (select count(distinct d) from (
          select es.dono as d from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where r.dia >= de
          union all select alvo from sin_enc_notas where dia >= de
          union all select dono from sin_espelhos where (auto_em at time zone 'America/Sao_Paulo')::date >= de) x),
      'com_auto_p', (select count(*) from sin_espelhos where modelo = 'p' and auto is not null),
      'com_auto_r', (select count(*) from sin_espelhos where modelo = 'r' and auto is not null),
      'mapa_ligado', (select count(*) from sin_pessoas where mapa_visivel),
      'mapa_agora', (select count(*) from sin_posicoes where em > now() - interval '30 minutes'),
      'bloqueadas', (select count(*) from sin_pessoas where bloqueado)),
    'espelho', jsonb_build_object(
      'circulos_p', (select count(*) from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id where es.modelo = 'p'),
      'circulos_r', (select count(*) from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id where es.modelo = 'r'),
      'respostas_p', (select count(*) from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where es.modelo = 'p'),
      'respostas_r', (select count(*) from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where es.modelo = 'r'),
      'liberadas', (select count(*) from sin_respostas where liberada),
      'esperando', (select count(*) from sin_respostas where not liberada),
      'periodo', (select count(*) from sin_respostas where dia >= de)),
    'encontros', jsonb_build_object(
      'notas', (select count(*) from sin_enc_notas),
      'liberadas', (select count(*) from sin_enc_notas where liberada),
      'esperando', (select count(*) from sin_enc_notas where not liberada),
      'periodo', (select count(*) from sin_enc_notas where dia >= de),
      'pares_periodo', (select count(*) from sin_pares where dia >= de),
      'fichas_abertas', (select count(*) from sin_fichas where expira > now()),
      'com_nota', (select count(*) from sin_pessoas p where (public._sin_nota(p.user_id) ->> 'geral') is not null)),
    'por_dia', (select coalesce(jsonb_agg(jsonb_build_object('dia', g::date,
        'respostas', (select count(*) from sin_respostas where dia = g::date),
        'encontros', (select count(*) from sin_enc_notas where dia = g::date),
        'novas', (select count(*) from sin_pessoas where (criado_em at time zone 'America/Sao_Paulo')::date = g::date)) order by g), '[]'::jsonb)
      from generate_series(de, hoje, interval '1 day') g),
    -- picos: uma pessoa com 10 ou mais respostas de convite (ou notas de encontro) no mesmo dia
    'picos', (select coalesce(jsonb_agg(jsonb_build_object('id', public._sin_id_gestao(x.alvo), 'user_id', x.alvo,
        'nome', (select nome from sin_pessoas where user_id = x.alvo), 'dia', x.dia, 'tipo', x.tipo, 'n', x.n) order by x.dia desc, x.n desc), '[]'::jsonb)
      from (select es.dono as alvo, r.dia, 'convites' as tipo, count(*) as n
              from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id
              where r.dia >= de group by es.dono, r.dia having count(*) >= 10
            union all
            select alvo, dia, 'encontros', count(*) from sin_enc_notas where dia >= de group by alvo, dia having count(*) >= 10) x),
    'lista', (select coalesce(jsonb_agg(x order by (x ->> 'recebidas')::int desc, x ->> 'criado_em' desc), '[]'::jsonb) from (
      select jsonb_build_object('id', public._sin_id_gestao(p.user_id), 'user_id', p.user_id, 'nome', p.nome, 'criado_em', p.criado_em,
        'conta', case when u.email like 's-%@sintonia.nervia.com.br' then 'chave'
                      when u.raw_user_meta_data ->> 'origem' in ('sintonia', 'aura') then 'email' else 'ecossistema' end,
        'mapa', p.mapa_visivel, 'bloqueado', p.bloqueado, 'bloqueado_motivo', p.bloqueado_motivo,
        'auto_p', exists (select 1 from sin_espelhos where dono = p.user_id and modelo = 'p' and auto is not null),
        'auto_r', exists (select 1 from sin_espelhos where dono = p.user_id and modelo = 'r' and auto is not null),
        'circulos', (select count(*) from sin_circulos ci join sin_espelhos es on es.id = ci.espelho_id where es.dono = p.user_id),
        'recebidas', (select count(*) from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where es.dono = p.user_id and r.liberada)
                   + (select count(*) from sin_enc_notas where alvo = p.user_id and liberada),
        'respostas', (select count(*) from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where es.dono = p.user_id and r.liberada),
        'encontros', (select count(*) from sin_enc_notas where alvo = p.user_id and liberada),
        'nota', public._sin_nota(p.user_id) -> 'geral',
        'ultima', greatest((select max(r.dia) from sin_respostas r join sin_circulos ci on ci.id = r.circulo_id join sin_espelhos es on es.id = ci.espelho_id where es.dono = p.user_id and r.liberada),
                           (select max(dia) from sin_enc_notas where alvo = p.user_id and liberada))) as x
      from sin_pessoas p left join auth.users u on u.id = p.user_id) t));
end $$;

-- bloquear / desbloquear uma pessoa (motivo obrigatório para bloquear)
create or replace function public.sin_admin_bloquear(p_user uuid, p_bloquear boolean, p_motivo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p sin_pessoas; m text := trim(coalesce(p_motivo, ''));
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia.'; end if;
  select * into p from sin_pessoas where user_id = p_user;
  if p.user_id is null then raise exception 'Pessoa não encontrada.'; end if;
  if p_bloquear and length(m) < 5 then raise exception 'Informe o motivo do bloqueio (5 letras ou mais).'; end if;
  update sin_pessoas set bloqueado = coalesce(p_bloquear, false),
    bloqueado_motivo = case when p_bloquear then m end, bloqueado_em = case when p_bloquear then now() end
  where user_id = p_user;
  if p_bloquear then
    delete from sin_posicoes where user_id = p_user;
    delete from sin_qr where dono = p_user;
  end if;
  perform public.auditar(case when p_bloquear then 'sintonia_pessoa_bloqueada' else 'sintonia_pessoa_desbloqueada' end, null,
    jsonb_build_object('pessoa', public._sin_id_gestao(p_user), 'nome', p.nome, 'motivo', nullif(m, '')));
  return jsonb_build_object('ok', true);
end $$;

do $$ declare f text; begin
  foreach f in array array['sin_admin_painel(int)', 'sin_admin_bloquear(uuid,boolean,text)'] loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- o app de gestão na Área do Cliente (só a equipe Nervia o vê; fora da vitrine)
insert into public.apps (id, nome, descricao, url, icone, ordem, ativo, cartao_url, manual_url, situacao)
values ('sintonia', 'NVSintonia — gestão', 'Quantas pessoas usam o NVSintonia, convites e respostas, encontros, alertas e moderação.',
        '/apps/sintonia/', 'SN', 99, true, '/apps/sintonia/ajuda/cartao.html', '/apps/sintonia/ajuda/manual.html', 'oculto')
on conflict (id) do nothing;
