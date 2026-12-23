-- NVKaraoke: a busca procura primeiro nas listas do YouTube guardadas pela equipe (pedido do Marco em 23/12/2026),
-- sem gastar as 100 buscas por dia do YouTube. Para isso, título e canal dos vídeos das listas ficam em kar_videos.
-- Quem lê as listas no YouTube é a função karaoke-busca, chamada pelo pg_cron "karaoke-listas" só quando há lista
-- nova ou lida há mais de 7 dias (2 unidades da cota de 10.000 por dia a cada 50 vídeos). A leitura continua de onde parou.
alter table public.kar_listas
  add column if not exists lida_em       timestamptz,          -- última leitura completa
  add column if not exists lendo_desde   timestamptz,          -- leitura em andamento
  add column if not exists pagina        text not null default '',
  add column if not exists tentar_depois timestamptz,          -- reserva (uma leitura por vez) ou espera depois de falha
  add column if not exists falha         text;

create table if not exists public.kar_videos (
  lista_id bigint not null references public.kar_listas(id) on delete cascade,
  video    text not null check (video ~ '^[A-Za-z0-9_-]{11}$'),
  titulo   text not null,
  canal    text not null,
  busca    text not null,
  visto_em timestamptz not null default now(),
  primary key (lista_id, video)
);
alter table public.kar_videos enable row level security;
revoke all on public.kar_videos from anon, authenticated;

/** Sem acento, sem maiúscula, só letras e números separados por um espaço; "Jr" = "Júnior". */
create or replace function public._kar_norm(t text) returns text language sql immutable set search_path = public as $$
  select regexp_replace(' ' || trim(regexp_replace(translate(lower(normalize(coalesce(t, ''), NFC)), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn'), '[^a-z0-9]+', ' ', 'g')) || ' ', ' jr ', ' junior ', 'g') $$;

create or replace function public.kar_buscar(p_q text) returns jsonb
language sql stable security definer set search_path = public as $$
  with todas as (
    select distinct w from regexp_split_to_table(trim(public._kar_norm(left(p_q, 100))), ' ') w
     where w <> '' and w not in ('karaoke', 'videoke', 'letra', 'legendado', 'musica', 'com', 'dos', 'das')
  ), ps as (   -- "de", "do", "e" atrapalham mais do que ajudam; só valem se não houver outra palavra
    select w from todas where length(w) > 2 or not exists (select 1 from todas where length(w) > 2)
  ), achados as (
    select distinct on (v.video) v.video, v.titulo, v.canal, v.busca,
           (select count(*) from ps where position(' ' || w || ' ' in v.busca) > 0) as inteiras
      from public.kar_videos v
     where exists (select 1 from ps) and not exists (select 1 from ps where position(' ' || w in v.busca) = 0)
     order by v.video, v.lista_id
  ), primeiros as (
    select *, row_number() over (order by inteiras desc, (busca ~ ' (instrumental|playback|cifra) ' and busca !~ ' letra '), length(titulo), video) as n from achados
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', video, 'titulo', titulo, 'canal', canal) order by n), '[]'::jsonb) from primeiros where n <= 80 $$;

/** Próxima lista a ler; reserva por 4 minutos para duas rodadas não lerem a mesma. */
create or replace function public.kar_indice_tem() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.kar_listas where (lida_em is null or lida_em < now() - interval '7 days') and (tentar_depois is null or tentar_depois < now())) $$;

create or replace function public.kar_indice_proxima() returns jsonb language plpgsql security definer set search_path = public as $$
declare l public.kar_listas;
begin
  select * into l from public.kar_listas
   where (lida_em is null or lida_em < now() - interval '7 days') and (tentar_depois is null or tentar_depois < now())
   order by lida_em nulls first, id limit 1 for update skip locked;
  if not found then return null; end if;
  -- leitura parada há mais de um dia recomeça (o código da página do YouTube pode ter vencido)
  if l.lendo_desde is null or l.lendo_desde < now() - interval '1 day' then l.lendo_desde := now(); l.pagina := ''; end if;
  update public.kar_listas set lendo_desde = l.lendo_desde, pagina = l.pagina, tentar_depois = now() + interval '4 minutes' where id = l.id;
  return jsonb_build_object('id', l.id, 'ref', l.ref, 'pagina', l.pagina);
end $$;

create or replace function public.kar_indice_gravar(p_id bigint, p_videos jsonb, p_proxima text) returns void
language plpgsql security definer set search_path = public as $$
declare l public.kar_listas;
begin
  select * into l from public.kar_listas where id = p_id for update;
  if not found then return; end if;   -- a lista foi tirada durante a leitura
  insert into public.kar_videos (lista_id, video, titulo, canal, busca, visto_em)
  select distinct on (x.id) p_id, x.id, left(x.titulo, 200), left(x.canal, 100), public._kar_norm(x.titulo || ' ' || x.canal), now()
    from jsonb_to_recordset(p_videos) x(id text, titulo text, canal text)
   where x.id ~ '^[A-Za-z0-9_-]{11}$' and x.titulo !~* 'sem letra'
  on conflict (lista_id, video) do update set titulo = excluded.titulo, canal = excluded.canal, busca = excluded.busca, visto_em = excluded.visto_em;
  if coalesce(p_proxima, '') = '' or (select count(*) from public.kar_videos where lista_id = p_id and visto_em >= l.lendo_desde) >= 10000 then
    delete from public.kar_videos where lista_id = p_id and visto_em < l.lendo_desde;   -- saíram da lista
    update public.kar_listas set lida_em = now(), lendo_desde = null, pagina = '', tentar_depois = null, falha = null where id = p_id;
  else
    update public.kar_listas set pagina = p_proxima, tentar_depois = null, falha = null where id = p_id;
  end if;
end $$;

/** Falha do YouTube: guarda o motivo e tenta de novo, do começo, em 3 horas. O que já foi lido continua na busca, até 28 dias:
 *  as regras do YouTube (III.E.4) não deixam guardar dados dele por mais de 30 dias sem atualizar. */
create or replace function public.kar_indice_falha(p_id bigint, p_motivo text) returns void language sql security definer set search_path = public as $$
  update public.kar_listas set falha = left(p_motivo, 200), tentar_depois = now() + interval '3 hours', lendo_desde = null, pagina = '' where id = p_id;
  delete from public.kar_videos where lista_id = p_id and visto_em < now() - interval '28 days' $$;

create or replace function public.kar_listas_ler() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'ref', l.ref, 'nome', l.nome, 'lida', l.lida_em is not null, 'falha', l.falha,
    'videos', (select count(*) from public.kar_videos v where v.lista_id = l.id)) order by l.id), '[]'::jsonb) from public.kar_listas l $$;

revoke all on function public._kar_norm(text), public.kar_buscar(text), public.kar_indice_tem(), public.kar_indice_proxima(),
  public.kar_indice_gravar(bigint, jsonb, text), public.kar_indice_falha(bigint, text) from public, anon, authenticated;
grant execute on function public.kar_buscar(text) to anon, authenticated;
grant execute on function public.kar_indice_tem(), public.kar_indice_proxima(), public.kar_indice_gravar(bigint, jsonb, text), public.kar_indice_falha(bigint, text) to service_role;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.schedule('karaoke-listas', '*/3 * * * *', $c$
      select net.http_post(
        url     := (select decrypted_secret from vault.decrypted_secrets where name = 'buscador_url') || '/functions/v1/karaoke-busca',
        headers := jsonb_build_object('Content-Type', 'application/json',
                     'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'buscador_cron_secret')),
        body    := '{"modo": "listas"}'::jsonb,
        timeout_milliseconds := 10000)
      where public.kar_indice_tem()
    $c$);
  end if;
end $$;
