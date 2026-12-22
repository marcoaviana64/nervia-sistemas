-- NVKaraoke (site/karaoke/ e app karaoke-tv/): chave de liberação (pedido do Marco em 22/12/2026: "não quero qualquer um
-- usando; a chave só vale para um app instalado"). Prefixo kar_. Uso pessoal, fora da vitrine.
--   * kar_chaves: uma por aparelho. O código (NVK-XXXX-XXXX) fica legível só para a equipe Nervia, que o manda à pessoa.
--     O 1º aparelho que digita o código fica dono dele (aparelho_hash = sha256 do segredo guardado no aparelho).
--     Em outro aparelho o mesmo código é recusado até a equipe Nervia "liberar para outro aparelho".
--   * Sem leitura pela tela (RLS sem policy + revoke): a TV só chama kar_ativar / kar_conferir (anon); o painel, as de admin.
create table if not exists public.kar_chaves (
  id            bigint generated always as identity primary key,
  codigo        text not null unique check (codigo ~ '^NVK-[A-HJ-NP-Z2-9]{4}-[A-HJ-NP-Z2-9]{4}$'),
  nome          text not null check (length(nome) between 2 and 80),
  valida_ate    date,                       -- último dia de uso (Brasília); vazio = sem vencimento
  bloqueada_em  timestamptz,
  aparelho_hash text,
  aparelho      text,                       -- navegador do aparelho, só para reconhecer
  ativada_em    timestamptz,
  ultimo_uso    timestamptz,
  criada_em     timestamptz not null default now(),
  criada_por    uuid
);
create unique index if not exists kar_chaves_aparelho on public.kar_chaves (aparelho_hash) where aparelho_hash is not null;
create table if not exists public.kar_tentativas (
  id bigint generated always as identity primary key, ip text, em timestamptz not null default now()
);
create index if not exists kar_tentativas_ip on public.kar_tentativas (ip, em);
alter table public.kar_chaves enable row level security;
alter table public.kar_tentativas enable row level security;
revoke all on public.kar_chaves, public.kar_tentativas from anon, authenticated;

create or replace function public._kar_hash(p_token text) returns text language sql immutable set search_path = public as $$
  select encode(sha256(convert_to(p_token, 'UTF8')), 'hex') $$;
-- Motivo para não deixar usar (vazio = pode).
create or replace function public._kar_motivo(k public.kar_chaves) returns text language sql stable set search_path = public as $$
  select case when k.bloqueada_em is not null then 'Esta chave foi bloqueada. Fale com a Nervia.'
              when k.valida_ate < (now() at time zone 'America/Sao_Paulo')::date then 'Esta chave venceu em ' || to_char(k.valida_ate, 'DD/MM/YYYY') || '. Fale com a Nervia.' end $$;
revoke all on function public._kar_hash(text), public._kar_motivo(public.kar_chaves) from public, anon, authenticated;

-- O aparelho digita o código. Erro volta como resposta (não exceção) para a tentativa ficar contada.
create or replace function public.kar_ativar(p_codigo text, p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k public.kar_chaves; v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
        v_ip text; v_cod text; v_hash text; v_mot text;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then raise exception 'Aparelho inválido.'; end if;
  v_ip := coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(trim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), ''), '?');
  delete from public.kar_tentativas where em < now() - interval '2 days';
  if (select count(*) from public.kar_tentativas where ip = v_ip and em > now() - interval '15 minutes') >= 10 then
    return jsonb_build_object('ok', false, 'mensagem', 'Muitas tentativas. Espere 15 minutos e tente de novo.');
  end if;
  v_cod := regexp_replace(upper(coalesce(p_codigo, '')), '[^A-Z0-9]', '', 'g');
  if length(v_cod) = 11 and left(v_cod, 3) = 'NVK' then v_cod := substr(v_cod, 4); end if;
  select * into k from public.kar_chaves where codigo = 'NVK-' || left(v_cod, 4) || '-' || substr(v_cod, 5) for update;
  if not found then
    insert into public.kar_tentativas (ip) values (v_ip);
    return jsonb_build_object('ok', false, 'mensagem', 'Chave não encontrada. Confira as letras e os números.');
  end if;
  v_hash := public._kar_hash(p_token);
  if k.aparelho_hash is not null and k.aparelho_hash <> v_hash then
    insert into public.kar_tentativas (ip) values (v_ip);
    return jsonb_build_object('ok', false, 'mensagem', 'Esta chave já está em uso em outro aparelho. Peça outra à Nervia.');
  end if;
  v_mot := public._kar_motivo(k);
  if v_mot is not null then return jsonb_build_object('ok', false, 'mensagem', v_mot); end if;
  if k.aparelho_hash is null then
    -- o aparelho troca de chave: a antiga fica livre
    update public.kar_chaves set aparelho_hash = null, aparelho = null, ativada_em = null where aparelho_hash = v_hash;
    update public.kar_chaves set aparelho_hash = v_hash, aparelho = left(v_h ->> 'user-agent', 300), ativada_em = now(), ultimo_uso = now() where id = k.id;
    insert into public.auditoria (nome, papel, acao, ip, navegador, detalhes)
    values (k.nome || ' (pelo aparelho)', 'sistema', 'karaoke_chave_ativada', v_ip, left(v_h ->> 'user-agent', 300), jsonb_build_object('chave', k.id, 'nome', k.nome));
  end if;
  return jsonb_build_object('ok', true, 'nome', k.nome, 'valida_ate', k.valida_ate);
end $$;

-- Ao abrir e de hora em hora: este aparelho continua liberado?
create or replace function public.kar_conferir(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k public.kar_chaves; v_mot text;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then return jsonb_build_object('ok', false, 'mensagem', ''); end if;
  select * into k from public.kar_chaves where aparelho_hash = public._kar_hash(p_token);
  if not found then return jsonb_build_object('ok', false, 'mensagem', ''); end if;
  v_mot := public._kar_motivo(k);
  if v_mot is not null then return jsonb_build_object('ok', false, 'mensagem', v_mot); end if;
  update public.kar_chaves set ultimo_uso = now() where id = k.id and (ultimo_uso is null or ultimo_uso < now() - interval '10 minutes');
  return jsonb_build_object('ok', true, 'nome', k.nome, 'valida_ate', k.valida_ate);
end $$;
revoke all on function public.kar_ativar(text, text), public.kar_conferir(text) from public;
grant execute on function public.kar_ativar(text, text), public.kar_conferir(text) to anon, authenticated;

/* ---------- painel (equipe Nervia) ---------- */
create or replace function public.kar_chaves_ler() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not coalesce(public.eh_admin(), false) then raise exception 'Somente a equipe Nervia vê as chaves.'; end if;
  return coalesce((select jsonb_agg(to_jsonb(k) - 'aparelho_hash' - 'criada_por' || jsonb_build_object('em_uso', k.aparelho_hash is not null, 'motivo', public._kar_motivo(k)) order by k.id desc)
                   from public.kar_chaves k), '[]'::jsonb);
end $$;
create or replace function public.kar_chave_criar(p_nome text, p_valida_ate date default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare k public.kar_chaves; v_let constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; v_cod text; v_b bytea; i int;
begin
  if not coalesce(public.eh_admin(), false) then raise exception 'Somente a equipe Nervia cria chaves.'; end if;
  if length(trim(coalesce(p_nome, ''))) not between 2 and 80 then raise exception 'Escreva para quem é a chave.'; end if;
  if p_valida_ate < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'A validade já passou.'; end if;
  v_b := sha256(convert_to(gen_random_uuid()::text || gen_random_uuid()::text, 'UTF8')); v_cod := '';
  for i in 0..7 loop v_cod := v_cod || substr(v_let, get_byte(v_b, i) % 32 + 1, 1); end loop;
  insert into public.kar_chaves (codigo, nome, valida_ate, criada_por)
  values ('NVK-' || left(v_cod, 4) || '-' || right(v_cod, 4), trim(p_nome), p_valida_ate, auth.uid()) returning * into k;
  perform public.auditar('karaoke_chave_criada', null, jsonb_build_object('chave', k.id, 'nome', k.nome, 'valida_ate', k.valida_ate));
  return jsonb_build_object('id', k.id, 'codigo', k.codigo);
end $$;
create or replace function public.kar_chave_acao(p_id bigint, p_acao text) returns void
language plpgsql security definer set search_path = public as $$
declare k public.kar_chaves;
begin
  if not coalesce(public.eh_admin(), false) then raise exception 'Somente a equipe Nervia altera chaves.'; end if;
  select * into k from public.kar_chaves where id = p_id for update;
  if not found then raise exception 'Chave não encontrada.'; end if;
  if p_acao = 'liberar' then update public.kar_chaves set aparelho_hash = null, aparelho = null, ativada_em = null where id = p_id;
  elsif p_acao = 'bloquear' then update public.kar_chaves set bloqueada_em = now() where id = p_id and bloqueada_em is null;
  elsif p_acao = 'desbloquear' then update public.kar_chaves set bloqueada_em = null where id = p_id;
  else raise exception 'Ação inválida.'; end if;
  perform public.auditar('karaoke_chave_' || case p_acao when 'liberar' then 'liberada_outro_aparelho' when 'bloquear' then 'bloqueada' else 'desbloqueada' end, null, jsonb_build_object('chave', k.id, 'nome', k.nome));
end $$;
revoke all on function public.kar_chaves_ler(), public.kar_chave_criar(text, date), public.kar_chave_acao(bigint, text) from public, anon;
grant execute on function public.kar_chaves_ler(), public.kar_chave_criar(text, date), public.kar_chave_acao(bigint, text) to authenticated;
