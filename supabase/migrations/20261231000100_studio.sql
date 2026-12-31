-- Nervia Studio 1.0 (app "studio", prefixo std_; pedido do Marco em 31/12/2026): agenda, alunos e pedidos de horário
-- feitos pelo link público. Piloto sem cobrança com a Harmonia do Corpo (Pilates e Fisioterapia).
--
-- Cada studio só vê os próprios dados: std_pode(studio) = equipe Nervia ou login em std_membros de studio ativo.
-- A tela só LÊ as tabelas (RLS); toda gravação é por função std_*, com auditoria "studio_*".
-- Horário ocupado: no mesmo instante só cabe UM serviço (um profissional); o mesmo serviço no mesmo início aceita até
-- "vagas" pessoas (turma). Pedido do site ainda sem resposta também segura o lugar.
-- SEM dado de saúde: não há prontuário; os registros de auditoria não levam o nome nem a observação do aluno.

create table public.std_studios (
  id             bigint generated always as identity primary key,
  slug           text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) between 3 and 40),
  nome           text not null check (length(btrim(nome)) between 2 and 80),
  profissional   text not null default '',
  whatsapp       text not null default '' check (whatsapp ~ '^(55[0-9]{10,11})?$'),
  endereco       text not null default '',
  agendamento    boolean not null default false,                 -- link público aberto
  antecedencia_h int not null default 3 check (antecedencia_h between 0 and 168),
  dias_abertos   int not null default 14 check (dias_abertos between 1 and 60),
  ativo          boolean not null default true,
  criado_em      timestamptz not null default now()
);
create table public.std_membros (
  studio_id bigint not null references public.std_studios on delete cascade,
  user_id   uuid not null references auth.users on delete cascade,
  criado_em timestamptz not null default now(),
  primary key (studio_id, user_id)
);
create table public.std_servicos (
  id          bigint generated always as identity primary key,
  studio_id   bigint not null references public.std_studios on delete cascade,
  nome        text not null check (length(btrim(nome)) between 2 and 80),
  duracao_min int not null default 60 check (duracao_min between 10 and 480),
  vagas       int not null default 1 check (vagas between 1 and 50),
  no_site     boolean not null default true,
  ativo       boolean not null default true,
  ordem       int not null default 0,
  unique (id, studio_id)
);
create table public.std_horarios (
  id        bigint generated always as identity primary key,
  studio_id bigint not null references public.std_studios on delete cascade,
  dia       int not null check (dia between 1 and 7),            -- isodow: 1 = segunda … 7 = domingo
  ini       time not null,
  fim       time not null,
  check (fim > ini)
);
create table public.std_bloqueios (
  id        bigint generated always as identity primary key,
  studio_id bigint not null references public.std_studios on delete cascade,
  inicio    timestamptz not null,
  fim       timestamptz not null,
  motivo    text not null default '',
  check (fim > inicio)
);
create table public.std_alunos (
  id        bigint generated always as identity primary key,
  studio_id bigint not null references public.std_studios on delete cascade,
  nome      text not null check (length(btrim(nome)) between 2 and 80),
  whatsapp  text not null default '' check (whatsapp ~ '^(55[0-9]{10,11})?$'),
  plano     text not null default '',
  obs       text not null default '',
  ativo     boolean not null default true,
  origem    text not null default 'studio' check (origem in ('studio', 'site')),
  criado_em timestamptz not null default now(),
  unique (id, studio_id)
);
create table public.std_agenda (
  id         bigint generated always as identity primary key,
  studio_id  bigint not null references public.std_studios on delete cascade,
  servico_id bigint not null,
  aluno_id   bigint not null,
  inicio     timestamptz not null,
  fim        timestamptz not null,
  situacao   text not null default 'marcado' check (situacao in ('marcado', 'realizado', 'faltou', 'cancelado')),
  serie      uuid,
  origem     text not null default 'studio' check (origem in ('studio', 'site')),
  criado_em  timestamptz not null default now(),
  check (fim > inicio),
  foreign key (servico_id, studio_id) references public.std_servicos (id, studio_id),
  foreign key (aluno_id, studio_id) references public.std_alunos (id, studio_id)
);
create index std_agenda_inicio on public.std_agenda (studio_id, inicio);
create index std_agenda_aluno on public.std_agenda (aluno_id, inicio);
create unique index std_agenda_sem_repetir on public.std_agenda (aluno_id, inicio) where situacao <> 'cancelado';
create table public.std_pedidos (
  id            bigint generated always as identity primary key,
  studio_id     bigint not null references public.std_studios on delete cascade,
  servico_id    bigint not null,
  inicio        timestamptz not null,
  fim           timestamptz not null,
  nome          text not null,
  whatsapp      text not null,
  situacao      text not null default 'novo' check (situacao in ('novo', 'confirmado', 'recusado')),
  agenda_id     bigint references public.std_agenda on delete set null,
  aceite_em     timestamptz not null default now(),
  ip            text,
  criado_em     timestamptz not null default now(),
  respondido_em timestamptz,
  foreign key (servico_id, studio_id) references public.std_servicos (id, studio_id)
);
create index std_pedidos_inicio on public.std_pedidos (studio_id, inicio);
create index std_pedidos_ip on public.std_pedidos (ip, criado_em);

-- ---------------------------------------------------------------- permissões
create or replace function public.std_pode(p_studio bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select public.eh_admin() or exists (select 1 from public.std_membros m join public.std_studios s on s.id = m.studio_id
    where m.studio_id = p_studio and m.user_id = auth.uid() and s.ativo)
$$;
create or replace function public.std_meus() returns setof bigint
language sql stable security definer set search_path = public as $$
  select id from public.std_studios s where public.eh_admin()
    or (s.ativo and exists (select 1 from public.std_membros m where m.studio_id = s.id and m.user_id = auth.uid()))
$$;
revoke execute on function public.std_pode(bigint), public.std_meus() from public, anon;
grant execute on function public.std_pode(bigint), public.std_meus() to authenticated;

do $$ declare t text; begin
  foreach t in array array['std_studios','std_membros','std_servicos','std_horarios','std_bloqueios','std_alunos','std_agenda','std_pedidos'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    if t = 'std_membros' then continue; end if;                  -- só pela std_membros_ler
    execute format('create policy %I on public.%I for select to authenticated using (%s in (select public.std_meus()))',
      t || '_ler', t, case when t = 'std_studios' then 'id' else 'studio_id' end);
    if t <> 'std_pedidos' then execute format('grant select on public.%I to authenticated', t); end if;
  end loop;
end $$;
-- o IP de quem pediu não vai para a tela
grant select (id, studio_id, servico_id, inicio, fim, nome, whatsapp, situacao, agenda_id, criado_em, respondido_em) on public.std_pedidos to authenticated;

create or replace function public._std_exigir(p_studio bigint) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if p_studio is null or not public.std_pode(p_studio) then raise exception 'Seu login não tem acesso a este studio.'; end if;
end $$;
create or replace function public._std_auditar(p_acao text, p_studio bigint, p_det jsonb) returns void
language sql security definer set search_path = public as $$
  select public.auditar('studio_' || p_acao, null, jsonb_build_object('studio', (select nome from public.std_studios where id = p_studio)) || coalesce(p_det, '{}'))
$$;
create or replace function public._std_zap(p text) returns text
language plpgsql immutable as $$
declare v text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
begin
  if v = '' then return ''; end if;
  if length(v) in (10, 11) then v := '55' || v; end if;
  if v !~ '^55[0-9]{10,11}$' then raise exception 'WhatsApp inválido: informe o DDD e o número.'; end if;
  return v;
end $$;

-- ---------------------------------------------------------------- horário livre
-- Devolve o motivo de não caber (null = livre). p_ped / p_age = registro que está sendo confirmado ou remarcado.
create or replace function public._std_ocupado(p_studio bigint, p_servico bigint, p_ini timestamptz, p_ped bigint default null, p_age bigint default null)
returns text language plpgsql stable security definer set search_path = public as $$
declare s public.std_servicos; v_fim timestamptz; v_l timestamp; v_lf timestamp; n int;
begin
  select * into s from public.std_servicos where id = p_servico and studio_id = p_studio;
  if not found then return 'Serviço não encontrado.'; end if;
  v_fim := p_ini + make_interval(mins => s.duracao_min);
  v_l := p_ini at time zone 'America/Sao_Paulo'; v_lf := v_fim at time zone 'America/Sao_Paulo';
  if v_lf::date <> v_l::date or not exists (select 1 from public.std_horarios h where h.studio_id = p_studio
      and h.dia = extract(isodow from v_l) and h.ini <= v_l::time and h.fim >= v_lf::time) then
    return 'Fora do horário de atendimento.';
  end if;
  if exists (select 1 from public.std_bloqueios b where b.studio_id = p_studio and b.inicio < v_fim and b.fim > p_ini) then
    return 'O studio está fechado neste horário.';
  end if;
  if exists (select 1 from public.std_agenda a where a.studio_id = p_studio and a.situacao <> 'cancelado' and a.id is distinct from p_age
       and a.inicio < v_fim and a.fim > p_ini and not (a.servico_id = p_servico and a.inicio = p_ini))
     or exists (select 1 from public.std_pedidos q where q.studio_id = p_studio and q.situacao = 'novo' and q.id is distinct from p_ped
       and q.inicio < v_fim and q.fim > p_ini and not (q.servico_id = p_servico and q.inicio = p_ini)) then
    return 'Já existe outro atendimento neste horário.';
  end if;
  select (select count(*) from public.std_agenda a where a.studio_id = p_studio and a.servico_id = p_servico and a.inicio = p_ini and a.situacao <> 'cancelado' and a.id is distinct from p_age)
       + (select count(*) from public.std_pedidos q where q.studio_id = p_studio and q.servico_id = p_servico and q.inicio = p_ini and q.situacao = 'novo' and q.id is distinct from p_ped) into n;
  if n >= s.vagas then return case when s.vagas = 1 then 'Horário já ocupado.' else 'Turma cheia neste horário.' end; end if;
  return null;
end $$;

-- ---------------------------------------------------------------- link público (sem login)
create or replace function public.std_publico(p_slug text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('nome', s.nome, 'profissional', s.profissional, 'whatsapp', s.whatsapp, 'endereco', s.endereco,
    'aberto', s.agendamento, 'hoje', (now() at time zone 'America/Sao_Paulo')::date, 'dias', s.dias_abertos,
    'semana', coalesce((select jsonb_agg(distinct h.dia) from public.std_horarios h where h.studio_id = s.id), '[]'),
    'servicos', case when s.agendamento then coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'nome', v.nome, 'min', v.duracao_min) order by v.ordem, v.id)
       from public.std_servicos v where v.studio_id = s.id and v.ativo and v.no_site), '[]') else '[]'::jsonb end)
  from public.std_studios s where s.slug = p_slug and s.ativo
$$;

create or replace function public.std_livres(p_slug text, p_servico bigint, p_dia date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare st public.std_studios; sv public.std_servicos; h record; t timestamp; v_r jsonb := '[]'; v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select * into st from public.std_studios where slug = p_slug and ativo and agendamento;
  if not found then return v_r; end if;
  select * into sv from public.std_servicos where id = p_servico and studio_id = st.id and ativo and no_site;
  if not found or p_dia is null or p_dia < v_hoje or p_dia > v_hoje + st.dias_abertos then return v_r; end if;
  for h in select ini, fim from public.std_horarios where studio_id = st.id and dia = extract(isodow from p_dia) order by ini loop
    t := p_dia + h.ini;
    while t + make_interval(mins => sv.duracao_min) <= p_dia + h.fim loop
      if t at time zone 'America/Sao_Paulo' >= now() + make_interval(hours => st.antecedencia_h)
         and public._std_ocupado(st.id, sv.id, t at time zone 'America/Sao_Paulo') is null
         and not v_r ? to_char(t, 'HH24:MI') then
        v_r := v_r || to_jsonb(to_char(t, 'HH24:MI'));
      end if;
      t := t + make_interval(mins => sv.duracao_min);
    end loop;
  end loop;
  return v_r;
end $$;

create or replace function public.std_pedir(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare st public.std_studios; sv public.std_servicos; v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
        v_ip text; v_nome text; v_zap text; v_ini timestamptz; v_id bigint;
begin
  if coalesce(p ->> 'site', '') <> '' then return jsonb_build_object('ok', true); end if;       -- campo escondido (robô)
  select * into st from public.std_studios where slug = p ->> 'studio' and ativo and agendamento;
  if not found then raise exception 'O agendamento pelo site está fechado. Fale direto com o studio.'; end if;
  v_nome := regexp_replace(btrim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g');
  if length(v_nome) not between 2 and 80 then raise exception 'Escreva o seu nome.'; end if;
  v_zap := public._std_zap(p ->> 'whatsapp');
  if v_zap = '' then raise exception 'Informe o WhatsApp com DDD.'; end if;
  if (p ->> 'aceite') is distinct from 'true' then raise exception 'Marque a autorização para o studio entrar em contato.'; end if;
  v_ip := coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(btrim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), ''));
  perform pg_advisory_xact_lock(hashtext('std'), st.id::int);
  if v_ip is not null and (select count(*) from public.std_pedidos where ip = v_ip and criado_em > now() - interval '1 hour') >= 6 then
    raise exception 'Muitos pedidos deste aparelho. Tente mais tarde ou fale direto com o studio.';
  end if;
  if (select count(*) from public.std_pedidos where studio_id = st.id and whatsapp = v_zap and situacao = 'novo' and inicio > now()) >= 3 then
    raise exception 'Você já tem 3 pedidos esperando resposta. Aguarde a confirmação do studio.';
  end if;
  select * into sv from public.std_servicos where id = (p ->> 'servico')::bigint and studio_id = st.id and ativo and no_site;
  if not found then raise exception 'Escolha o serviço.'; end if;
  -- só vale um horário que a própria página oferece
  if not coalesce(public.std_livres(st.slug, sv.id, (p ->> 'dia')::date) ? (p ->> 'hora'), false) then
    raise exception 'Este horário acabou de ser ocupado. Escolha outro.';
  end if;
  v_ini := ((p ->> 'dia')::date + (p ->> 'hora')::time) at time zone 'America/Sao_Paulo';
  if exists (select 1 from public.std_pedidos where studio_id = st.id and whatsapp = v_zap and situacao = 'novo' and inicio = v_ini) then
    raise exception 'Você já pediu este horário. Aguarde a confirmação do studio.';
  end if;
  insert into public.std_pedidos (studio_id, servico_id, inicio, fim, nome, whatsapp, ip)
  values (st.id, sv.id, v_ini, v_ini + make_interval(mins => sv.duracao_min), v_nome, v_zap, v_ip) returning id into v_id;
  perform public._std_auditar('pedido_recebido', st.id, jsonb_build_object('pedido', v_id, 'inicio', v_ini, 'ip', v_ip));
  return jsonb_build_object('ok', true, 'pedido', v_id);
end $$;

-- ---------------------------------------------------------------- alunos
create or replace function public.std_aluno_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; v_st bigint := (p ->> 'studio_id')::bigint; v_zap text := public._std_zap(p ->> 'whatsapp');
        v_nome text := regexp_replace(btrim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g');
begin
  if v_id is not null then select studio_id into v_st from public.std_alunos where id = v_id; end if;
  perform public._std_exigir(v_st);
  if length(v_nome) not between 2 and 80 then raise exception 'Informe o nome do aluno.'; end if;
  if v_id is null then
    insert into public.std_alunos (studio_id, nome, whatsapp, plano, obs)
    values (v_st, v_nome, v_zap, left(btrim(coalesce(p ->> 'plano', '')), 80), left(btrim(coalesce(p ->> 'obs', '')), 500)) returning id into v_id;
    perform public._std_auditar('aluno_criado', v_st, jsonb_build_object('aluno', v_id));
  else
    update public.std_alunos set nome = v_nome, whatsapp = v_zap, plano = left(btrim(coalesce(p ->> 'plano', '')), 80),
      obs = left(btrim(coalesce(p ->> 'obs', '')), 500), ativo = coalesce((p ->> 'ativo')::boolean, ativo) where id = v_id;
    perform public._std_auditar('aluno_alterado', v_st, jsonb_build_object('aluno', v_id));
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------- agenda
-- semanas > 1 = repete no mesmo dia e hora; semana sem lugar é pulada e devolvida em "puladas".
-- encaixe = true marca mesmo com o horário ocupado ou fora do expediente (a tela pergunta antes).
create or replace function public.std_agendar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_st bigint := (p ->> 'studio_id')::bigint; v_al bigint := (p ->> 'aluno_id')::bigint; sv public.std_servicos;
        v_sem int := coalesce((p ->> 'semanas')::int, 1); v_enc boolean := coalesce((p ->> 'encaixe')::boolean, false);
        v_base timestamp; v_ini timestamptz; v_mot text; v_serie uuid; v_ok int := 0; v_pul jsonb := '[]'; i int;
begin
  perform public._std_exigir(v_st);
  if v_sem not between 1 and 52 then raise exception 'Repita de 1 a 52 semanas.'; end if;
  if (p ->> 'dia') is null or (p ->> 'hora') is null then raise exception 'Informe o dia e a hora.'; end if;
  if not exists (select 1 from public.std_alunos where id = v_al and studio_id = v_st and ativo) then raise exception 'Escolha o aluno.'; end if;
  select * into sv from public.std_servicos where id = (p ->> 'servico_id')::bigint and studio_id = v_st and ativo;
  if not found then raise exception 'Escolha o serviço.'; end if;
  perform pg_advisory_xact_lock(hashtext('std'), v_st::int);
  v_base := (p ->> 'dia')::date + (p ->> 'hora')::time;
  if v_sem > 1 then v_serie := gen_random_uuid(); end if;
  for i in 0 .. v_sem - 1 loop
    v_ini := (v_base + make_interval(days => 7 * i)) at time zone 'America/Sao_Paulo';
    v_mot := null;
    if exists (select 1 from public.std_agenda where aluno_id = v_al and inicio = v_ini and situacao <> 'cancelado') then
      v_mot := 'Este aluno já está marcado neste horário.';
    elsif not v_enc then v_mot := public._std_ocupado(v_st, sv.id, v_ini); end if;
    if v_mot is not null then
      if v_sem = 1 then raise exception '%', v_mot; end if;
      v_pul := v_pul || jsonb_build_object('dia', (v_base::date + 7 * i), 'motivo', v_mot); continue;
    end if;
    insert into public.std_agenda (studio_id, servico_id, aluno_id, inicio, fim, serie)
    values (v_st, sv.id, v_al, v_ini, v_ini + make_interval(mins => sv.duracao_min), v_serie);
    v_ok := v_ok + 1;
  end loop;
  if v_ok = 0 then raise exception 'Nenhuma semana tinha lugar neste horário.'; end if;
  perform public._std_auditar('agendado', v_st, jsonb_build_object('aluno', v_al, 'inicio', v_base, 'semanas', v_ok, 'encaixe', v_enc));
  return jsonb_build_object('marcados', v_ok, 'puladas', v_pul);
end $$;

-- p_situacao: marcado | realizado | faltou | cancelado; p_seguintes = cancela também as próximas da mesma série
create or replace function public.std_agenda_situacao(p_id bigint, p_situacao text, p_seguintes boolean default false) returns int
language plpgsql security definer set search_path = public as $$
declare a public.std_agenda; n int; v_mot text;
begin
  select * into a from public.std_agenda where id = p_id;
  perform public._std_exigir(a.studio_id);
  if p_situacao is null or p_situacao not in ('marcado', 'realizado', 'faltou', 'cancelado') then raise exception 'Situação inválida.'; end if;
  if p_situacao in ('realizado', 'faltou') and a.inicio > now() then raise exception 'Este atendimento ainda não aconteceu.'; end if;
  perform pg_advisory_xact_lock(hashtext('std'), a.studio_id::int);
  if a.situacao = 'cancelado' and p_situacao <> 'cancelado' then
    v_mot := public._std_ocupado(a.studio_id, a.servico_id, a.inicio, null, a.id);
    if v_mot is null and exists (select 1 from public.std_agenda where aluno_id = a.aluno_id and inicio = a.inicio and situacao <> 'cancelado') then
      v_mot := 'Este aluno já está marcado neste horário.'; end if;
    if v_mot is not null then raise exception '%', v_mot; end if;
  end if;
  update public.std_agenda set situacao = p_situacao where id = p_id
    or (p_seguintes and p_situacao = 'cancelado' and serie = a.serie and studio_id = a.studio_id and inicio > a.inicio and situacao = 'marcado');
  get diagnostics n = row_count;
  perform public._std_auditar('agenda_situacao', a.studio_id, jsonb_build_object('agenda', p_id, 'antes', a.situacao, 'depois', p_situacao, 'atendimentos', n));
  return n;
end $$;

create or replace function public.std_remarcar(p_id bigint, p_dia date, p_hora time, p_encaixe boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare a public.std_agenda; v_ini timestamptz := (p_dia + p_hora) at time zone 'America/Sao_Paulo'; v_mot text;
begin
  select * into a from public.std_agenda where id = p_id;
  perform public._std_exigir(a.studio_id);
  if v_ini is null then raise exception 'Informe o dia e a hora.'; end if;
  if a.situacao <> 'marcado' then raise exception 'Só dá para remarcar um atendimento marcado.'; end if;
  perform pg_advisory_xact_lock(hashtext('std'), a.studio_id::int);
  if exists (select 1 from public.std_agenda where aluno_id = a.aluno_id and inicio = v_ini and situacao <> 'cancelado' and id <> p_id) then
    raise exception 'Este aluno já está marcado neste horário.'; end if;
  if not coalesce(p_encaixe, false) then
    v_mot := public._std_ocupado(a.studio_id, a.servico_id, v_ini, null, p_id);
    if v_mot is not null then raise exception '%', v_mot; end if;
  end if;
  update public.std_agenda set inicio = v_ini, fim = v_ini + (a.fim - a.inicio) where id = p_id;
  perform public._std_auditar('remarcado', a.studio_id, jsonb_build_object('agenda', p_id, 'antes', a.inicio, 'depois', v_ini));
end $$;

-- ---------------------------------------------------------------- pedidos do site
-- Confirmar: usa o aluno com o mesmo WhatsApp e nome, ou cria. p_dia/p_hora = outro horário combinado com a pessoa.
create or replace function public.std_pedido_responder(p_id bigint, p_confirmar boolean, p_dia date default null, p_hora time default null) returns void
language plpgsql security definer set search_path = public as $$
declare q public.std_pedidos; v_ini timestamptz; v_al bigint; v_ag bigint; v_mot text;
begin
  select * into q from public.std_pedidos where id = p_id;
  perform public._std_exigir(q.studio_id);
  perform pg_advisory_xact_lock(hashtext('std'), q.studio_id::int);
  select * into q from public.std_pedidos where id = p_id for update;
  if q.situacao <> 'novo' then raise exception 'Este pedido já foi respondido.'; end if;
  if p_confirmar is null then raise exception 'Diga se confirma ou recusa.'; end if;
  if p_confirmar then
    v_ini := coalesce((p_dia + p_hora) at time zone 'America/Sao_Paulo', q.inicio);
    if v_ini < now() then raise exception 'Este horário já passou. Combine outro com a pessoa.'; end if;
    v_mot := public._std_ocupado(q.studio_id, q.servico_id, v_ini, q.id);
    if v_mot is not null then raise exception '%', v_mot; end if;
    select id into v_al from public.std_alunos where studio_id = q.studio_id and whatsapp = q.whatsapp and lower(nome) = lower(q.nome) order by ativo desc, id limit 1;
    if v_al is null then
      insert into public.std_alunos (studio_id, nome, whatsapp, origem) values (q.studio_id, q.nome, q.whatsapp, 'site') returning id into v_al;
    else update public.std_alunos set ativo = true where id = v_al and not ativo; end if;
    if exists (select 1 from public.std_agenda where aluno_id = v_al and inicio = v_ini and situacao <> 'cancelado') then
      raise exception 'Este aluno já está marcado neste horário.'; end if;
    insert into public.std_agenda (studio_id, servico_id, aluno_id, inicio, fim, origem)
    values (q.studio_id, q.servico_id, v_al, v_ini, v_ini + (q.fim - q.inicio), 'site') returning id into v_ag;
  end if;
  update public.std_pedidos set situacao = case when p_confirmar then 'confirmado' else 'recusado' end, agenda_id = v_ag, respondido_em = now() where id = p_id;
  perform public._std_auditar(case when p_confirmar then 'pedido_confirmado' else 'pedido_recusado' end, q.studio_id,
    jsonb_build_object('pedido', p_id, 'pedido_para', q.inicio, 'marcado_para', v_ini));
end $$;

-- ---------------------------------------------------------------- configuração (quem usa o studio)
create or replace function public.std_config_salvar(p jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_st bigint := (p ->> 'studio_id')::bigint; a public.std_studios; d public.std_studios; h jsonb; v_h jsonb := p -> 'horarios';
begin
  perform public._std_exigir(v_st);
  select * into a from public.std_studios where id = v_st for update;
  update public.std_studios set nome = btrim(coalesce(p ->> 'nome', nome)), profissional = left(btrim(coalesce(p ->> 'profissional', profissional)), 80),
    whatsapp = case when p ? 'whatsapp' then public._std_zap(p ->> 'whatsapp') else whatsapp end,
    endereco = left(btrim(coalesce(p ->> 'endereco', endereco)), 200), agendamento = coalesce((p ->> 'agendamento')::boolean, agendamento),
    antecedencia_h = coalesce((p ->> 'antecedencia_h')::int, antecedencia_h), dias_abertos = coalesce((p ->> 'dias_abertos')::int, dias_abertos)
  where id = v_st;
  if v_h is not null then
    delete from public.std_horarios where studio_id = v_st;
    for h in select * from jsonb_array_elements(v_h) loop
      if (h ->> 'fim')::time <= (h ->> 'ini')::time then raise exception 'O fim do horário tem de ser depois do início.'; end if;
      if exists (select 1 from public.std_horarios where studio_id = v_st and dia = (h ->> 'dia')::int and ini < (h ->> 'fim')::time and fim > (h ->> 'ini')::time) then
        raise exception 'Há dois períodos que se cruzam no mesmo dia.'; end if;
      insert into public.std_horarios (studio_id, dia, ini, fim) values (v_st, (h ->> 'dia')::int, (h ->> 'ini')::time, (h ->> 'fim')::time);
    end loop;
  end if;
  select * into d from public.std_studios where id = v_st;
  if d.agendamento and not exists (select 1 from public.std_horarios where studio_id = v_st) then
    raise exception 'Cadastre os horários de atendimento antes de abrir o link.'; end if;
  perform public._std_auditar('config_alterada', v_st, jsonb_build_object('antes', to_jsonb(a), 'depois', to_jsonb(d), 'horarios', v_h));
end $$;

create or replace function public.std_servico_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; v_st bigint := (p ->> 'studio_id')::bigint; v_nome text := btrim(coalesce(p ->> 'nome', '')); v_antes jsonb;
begin
  if v_id is not null then select studio_id, to_jsonb(s) into v_st, v_antes from public.std_servicos s where id = v_id; end if;
  perform public._std_exigir(v_st);
  if length(v_nome) not between 2 and 80 then raise exception 'Informe o nome do serviço.'; end if;
  if coalesce((p ->> 'duracao_min')::int, 0) not between 10 and 480 then raise exception 'A duração vai de 10 a 480 minutos.'; end if;
  if coalesce((p ->> 'vagas')::int, 0) not between 1 and 50 then raise exception 'As vagas vão de 1 a 50.'; end if;
  if v_id is null then
    insert into public.std_servicos (studio_id, nome, duracao_min, vagas, no_site, ordem)
    values (v_st, v_nome, (p ->> 'duracao_min')::int, (p ->> 'vagas')::int, coalesce((p ->> 'no_site')::boolean, true),
      (select coalesce(max(ordem), 0) + 1 from public.std_servicos where studio_id = v_st)) returning id into v_id;
  else
    update public.std_servicos set nome = v_nome, duracao_min = (p ->> 'duracao_min')::int, vagas = (p ->> 'vagas')::int,
      no_site = coalesce((p ->> 'no_site')::boolean, no_site), ativo = coalesce((p ->> 'ativo')::boolean, ativo) where id = v_id;
  end if;
  perform public._std_auditar('servico_salvo', v_st, jsonb_build_object('antes', v_antes, 'depois', (select to_jsonb(s) from public.std_servicos s where id = v_id)));
  return v_id;
end $$;

create or replace function public.std_bloquear(p_studio bigint, p_inicio timestamp, p_fim timestamp, p_motivo text) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  perform public._std_exigir(p_studio);
  if p_inicio is null or p_fim is null or p_fim <= p_inicio then raise exception 'O fim tem de ser depois do início.'; end if;
  insert into public.std_bloqueios (studio_id, inicio, fim, motivo)
  values (p_studio, p_inicio at time zone 'America/Sao_Paulo', p_fim at time zone 'America/Sao_Paulo', left(btrim(coalesce(p_motivo, '')), 80)) returning id into v_id;
  perform public._std_auditar('bloqueio_criado', p_studio, jsonb_build_object('inicio', p_inicio, 'fim', p_fim));
  return v_id;
end $$;
create or replace function public.std_desbloquear(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare b public.std_bloqueios;
begin
  select * into b from public.std_bloqueios where id = p_id;
  perform public._std_exigir(b.studio_id);
  delete from public.std_bloqueios where id = p_id;
  perform public._std_auditar('bloqueio_retirado', b.studio_id, jsonb_build_object('inicio', b.inicio, 'fim', b.fim));
end $$;

-- ---------------------------------------------------------------- só a equipe Nervia: studios e quem usa
create or replace function public.std_studio_salvar(p jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint := (p ->> 'id')::bigint; v_slug text := lower(btrim(coalesce(p ->> 'slug', '')));
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia cadastra studios.'; end if;
  if v_id is null then
    if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_slug) not between 3 and 40 then raise exception 'Endereço do link inválido: use letras minúsculas, números e hífen.'; end if;
    if exists (select 1 from public.std_studios where slug = v_slug) then raise exception 'Já existe um studio com este endereço de link.'; end if;
    insert into public.std_studios (slug, nome) values (v_slug, btrim(p ->> 'nome')) returning id into v_id;
  else
    update public.std_studios set ativo = coalesce((p ->> 'ativo')::boolean, ativo) where id = v_id;
  end if;
  perform public._std_auditar('studio_salvo', v_id, p);
  return v_id;
end $$;
create or replace function public.std_membros_ler(p_studio bigint) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia vê os acessos.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', p.user_id, 'email', p.email, 'nome', p.nome) order by p.email)
    from public.std_membros m join public.perfis p using (user_id) where m.studio_id = p_studio), '[]');
end $$;
create or replace function public.std_membro_salvar(p_studio bigint, p_email text, p_incluir boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_u uuid;
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia define os acessos.'; end if;
  select user_id into v_u from public.perfis where lower(email) = lower(btrim(p_email));
  if v_u is null then raise exception 'Não há login com este e-mail. Crie antes em Administração → Logins.'; end if;
  if not exists (select 1 from public.std_studios where id = p_studio) then raise exception 'Studio não encontrado.'; end if;
  if p_incluir then
    insert into public.std_membros (studio_id, user_id) values (p_studio, v_u) on conflict do nothing;
    insert into public.app_acessos (user_id, app_id) values (v_u, 'studio') on conflict do nothing;
  else
    delete from public.std_membros where studio_id = p_studio and user_id = v_u;
    if not exists (select 1 from public.std_membros where user_id = v_u) then delete from public.app_acessos where user_id = v_u and app_id = 'studio'; end if;
  end if;
  perform public._std_auditar(case when p_incluir then 'acesso_liberado' else 'acesso_retirado' end, p_studio, jsonb_build_object('login', p_email));
end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure as r, p.proname as n from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname like 'std\_%' or p.proname like '\_std\_%') loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.r);
    if f.n in ('std_publico', 'std_livres', 'std_pedir') then execute format('grant execute on function %s to anon, authenticated', f.r);
    elsif f.n like 'std\_%' then execute format('grant execute on function %s to authenticated', f.r); end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- app e primeiro studio (piloto)
insert into public.apps (id, nome, descricao, url, icone, ordem, ativo, situacao, demo_url)
values ('studio', 'Nervia Studio', 'Agenda, alunos e pedidos de horário pelo site para studios, clínicas e consultórios.', '/apps/studio/', 'NS', 75, true, 'em_desenvolvimento', '')
on conflict (id) do update set url = excluded.url, ativo = true;
update public.apps set cartao_url = '/apps/studio/ajuda/cartao.html', manual_url = '/apps/studio/ajuda/manual.html' where id = 'studio';

-- Serviços e horários do modelo aprovado para apresentação: a Dra. Deborah confere antes de abrir o link (agendamento = false).
with s as (insert into public.std_studios (slug, nome, profissional, whatsapp)
  values ('harmonia-do-corpo', 'Harmonia do Corpo', 'Dra. Deborah', '5521982353913') returning id),
v as (insert into public.std_servicos (studio_id, nome, duracao_min, vagas, ordem)
  select s.id, x.nome, 60, x.vagas, x.ordem from s, (values ('Pilates em aparelhos', 1, 1), ('Pilates solo', 4, 2), ('Fisioterapia', 1, 3),
    ('Drenagem linfática manual', 1, 4), ('Miofibrolise (liberação miofascial)', 1, 5), ('Avaliação inicial', 1, 6)) x(nome, vagas, ordem) returning 1)
insert into public.std_horarios (studio_id, dia, ini, fim)
select s.id, d, time '07:00', time '20:00' from s, generate_series(1, 5) d union all select s.id, 6, time '08:00', time '12:00' from s;
