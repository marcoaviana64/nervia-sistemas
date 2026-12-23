-- NVKaraoke: listas e canais do YouTube para escolher músicas (pedido do Marco em 23/12/2026; as 7 primeiras são as que ele mandou).
-- Todos na festa veem; só a equipe Nervia inclui e tira (painel /karaoke/chaves.html). Os vídeos vêm da função karaoke-busca.
--   ref = playlist do YouTube (PL…, UU…, OL…, FL…), canal por código (UC…) ou canal por nome (@nome).
create table if not exists public.kar_listas (
  id         bigint generated always as identity primary key,
  ref        text not null unique check (ref ~ '^(@[^\s/?#&@]{3,60}|(PL|UU|OL|FL|UC)[A-Za-z0-9_-]{10,60})$'),
  nome       text not null check (length(nome) between 1 and 100),
  criada_em  timestamptz not null default now(),
  criada_por uuid
);
alter table public.kar_listas enable row level security;
revoke all on public.kar_listas from anon, authenticated;

create or replace function public.kar_listas_ler() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'ref', ref, 'nome', nome) order by id), '[]'::jsonb) from public.kar_listas $$;

create or replace function public.kar_lista_salvar(p_ref text, p_nome text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not coalesce(public.eh_admin(), false) then raise exception 'Somente a equipe Nervia inclui listas.'; end if;
  if coalesce(p_ref, '') !~ '^(@[^\s/?#&@]{3,60}|(PL|UU|OL|FL|UC)[A-Za-z0-9_-]{10,60})$' then raise exception 'Lista ou canal inválido.'; end if;
  if length(trim(coalesce(p_nome, ''))) not between 1 and 100 then raise exception 'Escreva o nome da lista (até 100 letras).'; end if;
  if (select count(*) from public.kar_listas) >= 100 then raise exception 'Já são 100 listas. Tire alguma antes.'; end if;
  if exists (select 1 from public.kar_listas where lower(ref) = lower(p_ref) and (ref like '@%' or ref = p_ref)) then raise exception 'Essa lista já está guardada.'; end if;
  insert into public.kar_listas (ref, nome, criada_por) values (p_ref, trim(p_nome), auth.uid());
  perform public.auditar('karaoke_lista_incluida', null, jsonb_build_object('ref', p_ref, 'nome', trim(p_nome)));
end $$;

create or replace function public.kar_lista_excluir(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare l public.kar_listas;
begin
  if not coalesce(public.eh_admin(), false) then raise exception 'Somente a equipe Nervia tira listas.'; end if;
  delete from public.kar_listas where id = p_id returning * into l;
  if not found then raise exception 'Lista não encontrada.'; end if;
  perform public.auditar('karaoke_lista_retirada', null, jsonb_build_object('ref', l.ref, 'nome', l.nome));
end $$;
revoke all on function public.kar_listas_ler(), public.kar_lista_salvar(text, text), public.kar_lista_excluir(bigint) from public, anon;
grant execute on function public.kar_listas_ler() to anon, authenticated;
grant execute on function public.kar_lista_salvar(text, text), public.kar_lista_excluir(bigint) to authenticated;

insert into public.kar_listas (ref, nome) values
  ('PLJn4hP4ODKFwNt61c1HEjI0jd-TsNXvQz', 'Os Melhores Karaokês (Filtr Brasil)'),
  ('PL-7NkxlnsDlWQuUmlNvVgjZVngpGoUal1', 'Músicas de karaokê (Yokee)'),
  ('@cante_karaoke', 'Cante Karaokê'),
  ('PLAciPHROzKC5hQm6KSq9gi_LbAlncBj18', 'Melhores Karaokês em Português (KaraokeMedia)'),
  ('@muramatsukaraoke', 'Muramatsu Karaoke'),
  ('@singerkaraoke', 'Singer! Karaokê'),
  ('@SuaVozeViolão', 'Sua Voz e Violão')
on conflict (ref) do nothing;
