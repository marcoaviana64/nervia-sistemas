-- Corrida contra o relógio (TurboLiga, nome provisório). Pedido do Marco em 03/12/2026: em vez da corrida online em tempo
-- real (arquivada: custo alto), cada um corre sozinho quando quiser; o tempo vai para o ranking da pista, com rankings
-- separados de celular e computador ("no celular a dificuldade é maior") e grupos com senha para comparar com a turma.
--
-- A corrida roda inteira no navegador. O servidor só recebe UMA gravação pequena por corrida (tempos, setores e o
-- trajeto da melhor volta, ~5 KB) e devolve o ranking quando alguém abre. Sem tempo real, sem Edge Function.
-- Sem login da Plataforma: o jogador escolhe um apelido e o navegador guarda um token (só o sha256 fica no banco).
-- Tabelas com prefixo cor_, sem leitura direta pela tela: tudo pelas funções abaixo (security definer).
-- Não toca em nenhuma tabela de outro app.

create table public.cor_jogadores (
  id            uuid primary key default gen_random_uuid(),
  token_hash    text not null unique,
  apelido       text not null check (length(apelido) between 3 and 18),
  piloto        jsonb not null default '{}'::jsonb check (length(piloto::text) <= 600),   -- carta (aparência e atributos)
  ip            text,
  criado_em     timestamptz not null default now(),
  ultimo_envio  timestamptz
);
create unique index cor_jogadores_apelido on public.cor_jogadores (lower(apelido));
create index cor_jogadores_ip on public.cor_jogadores (ip, criado_em);

create table public.cor_corridas (
  id          bigint generated always as identity primary key,
  jogador_id  uuid not null references public.cor_jogadores on delete cascade,
  pista       text not null,
  disp        text not null check (disp in ('pc', 'cel')),
  volta       numeric(8,3),            -- melhor volta válida (vazio = nenhuma volta válida)
  setores     numeric(8,3)[],          -- setores da melhor volta
  total       numeric(9,3),            -- tempo das 3 voltas (só quando as 3 são válidas)
  voltas      numeric(8,3)[] not null,
  validas     boolean[] not null,
  piloto      jsonb not null default '{}'::jsonb,
  ip          text,
  criado_em   timestamptz not null default now()
);
create index cor_corridas_volta on public.cor_corridas (pista, disp, volta) where volta is not null;
create index cor_corridas_total on public.cor_corridas (pista, disp, total) where total is not null;
create index cor_corridas_jogador on public.cor_corridas (jogador_id, criado_em);

-- trajeto da melhor volta de cada jogador (o "fantasma"): [distância na volta, deslocamento lateral] a cada 0,1 s
create table public.cor_fantasmas (
  jogador_id    uuid not null references public.cor_jogadores on delete cascade,
  pista         text not null,
  disp          text not null check (disp in ('pc', 'cel')),
  volta         numeric(8,3) not null,
  pontos        jsonb not null,
  piloto        jsonb not null default '{}'::jsonb,
  atualizado_em timestamptz not null default now(),
  primary key (jogador_id, pista, disp)
);

create table public.cor_grupos (
  id          uuid primary key default gen_random_uuid(),
  codigo      text not null unique,
  nome        text not null check (length(nome) between 3 and 30),
  sal         text not null,
  senha_hash  text not null,
  criado_por  uuid references public.cor_jogadores on delete set null,
  criado_em   timestamptz not null default now()
);
create unique index cor_grupos_nome on public.cor_grupos (lower(nome));

create table public.cor_membros (
  grupo_id   uuid not null references public.cor_grupos on delete cascade,
  jogador_id uuid not null references public.cor_jogadores on delete cascade,
  entrou_em  timestamptz not null default now(),
  primary key (grupo_id, jogador_id)
);
create index cor_membros_jogador on public.cor_membros (jogador_id);

-- senhas erradas e grupos inexistentes (limite de tentativas)
create table public.cor_tentativas (
  id         bigint generated always as identity primary key,
  jogador_id uuid,
  ip         text,
  quando     timestamptz not null default now()
);
create index cor_tentativas_quando on public.cor_tentativas (quando);

alter table public.cor_jogadores  enable row level security;
alter table public.cor_corridas   enable row level security;
alter table public.cor_fantasmas  enable row level security;
alter table public.cor_grupos     enable row level security;
alter table public.cor_membros    enable row level security;
alter table public.cor_tentativas enable row level security;
revoke all on public.cor_jogadores, public.cor_corridas, public.cor_fantasmas, public.cor_grupos, public.cor_membros,
              public.cor_tentativas from anon, authenticated;

-- ---------------------------------------------------------------- auxiliares (não chamadas pela tela)
create or replace function public._cor_ip() returns text language sql stable as $$
  select left(coalesce(h ->> 'cf-connecting-ip', h ->> 'x-real-ip', nullif(trim(split_part(h ->> 'x-forwarded-for', ',', 1)), '')), 60)
    from (select coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb h) t
$$;

create or replace function public._cor_hash(p text) returns text language sql immutable as $$
  select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex')
$$;

-- comprimento da volta (o mesmo do jogo); pista desconhecida = vazio
create or replace function public._cor_pista(p text) returns numeric language sql immutable as $$
  select case p when 'serra-azul' then 2009.1 end
$$;

create or replace function public._cor_jogador(p_token text) returns public.cor_jogadores
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then raise exception 'Jogador não encontrado. Recarregue a página.'; end if;
  select * into j from public.cor_jogadores where token_hash = public._cor_hash(p_token);
  if not found then raise exception 'Jogador não encontrado. Recarregue a página.'; end if;
  return j;
end $$;

-- carta do piloto: só os campos conhecidos, com tipos conferidos
create or replace function public._cor_piloto(p jsonb) returns jsonb language plpgsql immutable as $$
declare r jsonb := '{}'::jsonb; k text; v text;
begin
  if jsonb_typeof(p) <> 'object' then return r; end if;
  if length(trim(coalesce(p ->> 'n', ''))) between 1 and 18 then r := r || jsonb_build_object('n', trim(p ->> 'n')); end if;
  if coalesce(p ->> 'c', '') ~ '^[A-Z]{2}$' then r := r || jsonb_build_object('c', p ->> 'c'); end if;
  foreach k in array array['skin', 'hair', 'suit', 'acc'] loop
    v := p ->> k;
    if coalesce(v, '') ~ '^#[0-9a-fA-F]{6}$' then r := r || jsonb_build_object(k, lower(v)); end if;
  end loop;
  if coalesce(p ->> 'hs', '') ~ '^[0-3]$' then r := r || jsonb_build_object('hs', (p ->> 'hs')::int); end if;
  if coalesce(p ->> 'num', '') ~ '^\d{1,2}$' and (p ->> 'num')::int between 1 and 99 then r := r || jsonb_build_object('num', (p ->> 'num')::int); end if;
  foreach k in array array['vel', 'cur', 'lar'] loop
    v := p ->> k;
    if coalesce(v, '') ~ '^\d{1,3}$' and v::int between 1 and 100 then r := r || jsonb_build_object(k, v::int); end if;
  end loop;
  return r;
end $$;

create or replace function public._cor_apelido(p text) returns text language plpgsql immutable as $$
declare a text := regexp_replace(trim(coalesce(p, '')), '\s+', ' ', 'g');
begin
  if length(a) < 3 or length(a) > 18 then raise exception 'O apelido precisa ter de 3 a 18 caracteres.'; end if;
  if a !~ '^[A-Za-z0-9À-ÖØ-öø-ÿ _.\-]+$' then raise exception 'Use só letras, números, espaço, ponto, hífen ou sublinhado no apelido.'; end if;
  return a;
end $$;

-- melhor tempo de cada jogador num filtro (uma linha por jogador)
create or replace function public._cor_melhores(p_pista text, p_disp text, p_tipo text, p_desde timestamptz, p_grupo uuid)
returns table (jogador_id uuid, tempo numeric, criado_em timestamptz, piloto jsonb)
language sql stable security definer set search_path = public as $$
  select distinct on (c.jogador_id) c.jogador_id, case when p_tipo = 'total' then c.total else c.volta end, c.criado_em, c.piloto
    from public.cor_corridas c
   where c.pista = p_pista and c.disp = p_disp and c.criado_em >= p_desde
     and (case when p_tipo = 'total' then c.total else c.volta end) is not null
     and (p_grupo is null or exists (select 1 from public.cor_membros m where m.grupo_id = p_grupo and m.jogador_id = c.jogador_id))
   order by c.jogador_id, case when p_tipo = 'total' then c.total else c.volta end, c.criado_em
$$;

-- posição de um jogador (empate: quem fez primeiro fica na frente)
create or replace function public._cor_posicao(p_jog uuid, p_pista text, p_disp text, p_tipo text, p_grupo uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  with m as (select * from public._cor_melhores(p_pista, p_disp, p_tipo, '-infinity', p_grupo)),
       r as (select jogador_id, row_number() over (order by tempo, criado_em) pos from m)
  select case when exists (select 1 from r where jogador_id = p_jog)
              then jsonb_build_object('pos', (select pos from r where jogador_id = p_jog), 'de', (select count(*) from r)) end
$$;

create or replace function public._cor_posicoes(p_jog uuid, p_pista text, p_tipo text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r jsonb := '{}'::jsonb; d text;
begin
  foreach d in array array['pc', 'cel'] loop
    r := r || jsonb_build_object(d, jsonb_build_object(
      'geral', public._cor_posicao(p_jog, p_pista, d, p_tipo, null),
      'grupos', coalesce((select jsonb_agg(jsonb_build_object('codigo', g.codigo, 'nome', g.nome,
                                 'posicao', public._cor_posicao(p_jog, p_pista, d, p_tipo, g.id)) order by g.nome)
                            from public.cor_membros m join public.cor_grupos g on g.id = m.grupo_id
                           where m.jogador_id = p_jog), '[]'::jsonb)));
  end loop;
  return r;
end $$;

-- ---------------------------------------------------------------- jogador
create or replace function public.cor_jogador_criar(p_apelido text, p_piloto jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_ap text := public._cor_apelido(p_apelido); v_tok text; v_id uuid; v_ip text := public._cor_ip();
begin
  if v_ip is not null and (select count(*) from public.cor_jogadores where ip = v_ip and criado_em > now() - interval '1 hour') >= 10 then
    raise exception 'Muitos jogadores criados nesta internet. Tente de novo mais tarde.';
  end if;
  if (select count(*) from public.cor_jogadores) >= 50000 then raise exception 'Cadastro de jogadores fechado no momento.'; end if;
  if exists (select 1 from public.cor_jogadores where lower(apelido) = lower(v_ap)) then
    raise exception 'Esse apelido já está em uso. Escolha outro.';
  end if;
  v_tok := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.cor_jogadores (token_hash, apelido, piloto, ip)
  values (public._cor_hash(v_tok), v_ap, public._cor_piloto(p_piloto), v_ip) returning id into v_id;
  return jsonb_build_object('id', v_id, 'apelido', v_ap, 'token', v_tok);   -- o token só volta aqui, uma vez
end $$;

create or replace function public.cor_jogador(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  return jsonb_build_object('id', j.id, 'apelido', j.apelido);
end $$;

create or replace function public.cor_jogador_apelido(p_token text, p_apelido text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token); v_ap text := public._cor_apelido(p_apelido);
begin
  if exists (select 1 from public.cor_jogadores where lower(apelido) = lower(v_ap) and id <> j.id) then
    raise exception 'Esse apelido já está em uso. Escolha outro.';
  end if;
  update public.cor_jogadores set apelido = v_ap where id = j.id;
  return jsonb_build_object('id', j.id, 'apelido', v_ap);
end $$;

-- ---------------------------------------------------------------- corrida
-- p = {pista, disp, voltas:[s,s,s], validas:[b,b,b], setores:[s1,s2,s3] (da melhor volta válida),
--      fantasma:[[dist, lado], ...] (da melhor volta válida, a cada 0,1 s), piloto:{carta}}
create or replace function public.cor_enviar(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_comp numeric := public._cor_pista(p ->> 'pista');
  v_disp text := p ->> 'disp';
  v_voltas numeric[]; v_val boolean[]; v_set numeric[];
  v_melhor numeric; v_total numeric; i int; n int; x jsonb; d numeric; d0 numeric; lado numeric;
  v_pil jsonb := public._cor_piloto(p -> 'piloto');
  v_gh public.cor_fantasmas; v_novo_gh boolean := false;
begin
  if p is null or jsonb_typeof(p) <> 'object' or length(p::text) > 40000 then raise exception 'Corrida inválida.'; end if;
  if v_comp is null then raise exception 'Pista desconhecida.'; end if;
  if v_disp is null or v_disp not in ('pc', 'cel') then raise exception 'Aparelho inválido.'; end if;
  if j.ultimo_envio > now() - interval '45 seconds' then raise exception 'Espere um pouco antes de enviar outra corrida.'; end if;
  if jsonb_typeof(p -> 'voltas') <> 'array' or jsonb_array_length(p -> 'voltas') <> 3
     or jsonb_typeof(p -> 'validas') <> 'array' or jsonb_array_length(p -> 'validas') <> 3 then raise exception 'Corrida inválida.'; end if;
  begin
    select array_agg(e::numeric order by o) into v_voltas from jsonb_array_elements_text(p -> 'voltas') with ordinality t(e, o);
    select array_agg(e::boolean order by o) into v_val from jsonb_array_elements_text(p -> 'validas') with ordinality t(e, o);
  exception when others then raise exception 'Corrida inválida.';
  end;
  for i in 1..3 loop
    -- volta mais rápida possível na pista: ~30 s com o carro mais veloz sem frear
    if v_voltas[i] is null or v_voltas[i] < 30 or v_voltas[i] > 600 then raise exception 'Corrida recusada: tempo de volta impossível.'; end if;
    if v_val[i] and (v_melhor is null or v_voltas[i] < v_melhor) then v_melhor := v_voltas[i]; end if;
  end loop;
  if v_val[1] and v_val[2] and v_val[3] then v_total := v_voltas[1] + v_voltas[2] + v_voltas[3]; end if;

  if v_melhor is not null then
    -- setores da melhor volta somam a volta
    if jsonb_typeof(p -> 'setores') <> 'array' or jsonb_array_length(p -> 'setores') <> 3 then raise exception 'Corrida inválida.'; end if;
    begin
      select array_agg(e::numeric order by o) into v_set from jsonb_array_elements_text(p -> 'setores') with ordinality t(e, o);
    exception when others then raise exception 'Corrida inválida.';
    end;
    if v_set[1] <= 0 or v_set[2] <= 0 or v_set[3] <= 0 or abs(v_set[1] + v_set[2] + v_set[3] - v_melhor) > 0.05 then
      raise exception 'Corrida recusada: os setores não batem com a volta.';
    end if;
    -- o trajeto da melhor volta confere com o tempo: um ponto a cada 0,1 s, sem pular trecho
    if jsonb_typeof(p -> 'fantasma') <> 'array' then raise exception 'Corrida recusada: falta o trajeto da volta.'; end if;
    n := jsonb_array_length(p -> 'fantasma');
    if abs(n - (v_melhor * 10 + 1.5)) > 2.5 then raise exception 'Corrida recusada: o trajeto não confere com o tempo.'; end if;
    i := 0; d0 := null;
    for x in select e from jsonb_array_elements(p -> 'fantasma') e loop
      begin
        if jsonb_typeof(x) <> 'array' or jsonb_array_length(x) <> 2 then raise exception 'x'; end if;
        d := (x ->> 0)::numeric; lado := (x ->> 1)::numeric;
      exception when others then raise exception 'Corrida recusada: trajeto inválido.';
      end;
      if abs(lado) > 13 then raise exception 'Corrida recusada: o trajeto sai da área da pista.'; end if;
      if d0 is null then
        if d < -1 or d > 10 then raise exception 'Corrida recusada: o trajeto não começa na linha.'; end if;
      elsif d - d0 < -0.5 or d - d0 > 7.6 then
        raise exception 'Corrida recusada: o trajeto pula um trecho da pista.';
      end if;
      d0 := d; i := i + 1;
    end loop;
    if d0 < v_comp - 1 then raise exception 'Corrida recusada: o trajeto não completa a volta.'; end if;
  end if;

  insert into public.cor_corridas (jogador_id, pista, disp, volta, setores, total, voltas, validas, piloto, ip)
  values (j.id, p ->> 'pista', v_disp, v_melhor, v_set, v_total, v_voltas, v_val, v_pil, public._cor_ip());
  update public.cor_jogadores set ultimo_envio = now(), piloto = case when v_pil = '{}'::jsonb then piloto else v_pil end where id = j.id;

  if v_melhor is not null then
    select * into v_gh from public.cor_fantasmas where jogador_id = j.id and pista = p ->> 'pista' and disp = v_disp;
    if not found or v_melhor < v_gh.volta then
      insert into public.cor_fantasmas (jogador_id, pista, disp, volta, pontos, piloto)
      values (j.id, p ->> 'pista', v_disp, v_melhor, p -> 'fantasma', v_pil)
      on conflict (jogador_id, pista, disp) do update
        set volta = excluded.volta, pontos = excluded.pontos, piloto = excluded.piloto, atualizado_em = now();
      v_novo_gh := true;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'volta', v_melhor, 'total', v_total, 'recorde_pessoal', v_novo_gh,
                            'posicoes', public._cor_posicoes(j.id, p ->> 'pista', 'volta'));
end $$;

-- ranking: p_tipo 'volta' | 'total'; p_periodo 'dia' (hoje, Brasília) | 'sem' (7 dias) | 'tudo'; p_grupo = código (só membro vê)
create or replace function public.cor_ranking(p_pista text, p_disp text, p_tipo text default 'volta', p_periodo text default 'tudo',
                                              p_grupo text default null, p_token text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_eu uuid; v_g uuid; v_desde timestamptz;
  v_tipo text := case when p_tipo = 'total' then 'total' else 'volta' end;
  v_linhas jsonb; v_minha jsonb;
begin
  if public._cor_pista(p_pista) is null or p_disp is null or p_disp not in ('pc', 'cel') then raise exception 'Ranking inválido.'; end if;
  if coalesce(p_token, '') <> '' then v_eu := (public._cor_jogador(p_token)).id; end if;
  if coalesce(p_grupo, '') <> '' then
    select id into v_g from public.cor_grupos where codigo = upper(p_grupo);
    if v_g is null or v_eu is null or not exists (select 1 from public.cor_membros where grupo_id = v_g and jogador_id = v_eu) then
      raise exception 'Você não está nesse grupo.';
    end if;
  end if;
  v_desde := case p_periodo
               when 'dia' then (date_trunc('day', now() at time zone 'America/Sao_Paulo')) at time zone 'America/Sao_Paulo'
               when 'sem' then now() - interval '7 days'
               else '-infinity'::timestamptz end;
  with m as (select * from public._cor_melhores(p_pista, p_disp, v_tipo, v_desde, v_g)),
       r as (select m.*, row_number() over (order by m.tempo, m.criado_em) pos from m),
       l as (select jsonb_build_object('pos', r.pos, 'id', r.jogador_id, 'apelido', jg.apelido, 'piloto', r.piloto,
                                       'tempo', r.tempo, 'quando', r.criado_em, 'eu', r.jogador_id = v_eu,
                                       'fantasma', exists (select 1 from public.cor_fantasmas f
                                                            where f.jogador_id = r.jogador_id and f.pista = p_pista and f.disp = p_disp)) o,
                    r.pos, r.jogador_id
               from r join public.cor_jogadores jg on jg.id = r.jogador_id)
  select coalesce(jsonb_agg(o order by pos) filter (where pos <= 100), '[]'::jsonb),
         (select o from l where jogador_id = v_eu and pos > 100)
    into v_linhas, v_minha from l;
  return jsonb_build_object('linhas', v_linhas, 'minha', v_minha);
end $$;

create or replace function public.cor_posicoes(p_token text, p_pista text, p_tipo text default 'volta') returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  if public._cor_pista(p_pista) is null then raise exception 'Pista desconhecida.'; end if;
  return public._cor_posicoes(j.id, p_pista, case when p_tipo = 'total' then 'total' else 'volta' end);
end $$;

create or replace function public.cor_fantasma(p_jogador uuid, p_pista text, p_disp text) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('volta', f.volta, 'pontos', f.pontos, 'piloto', f.piloto, 'apelido', j.apelido)
    from public.cor_fantasmas f join public.cor_jogadores j on j.id = f.jogador_id
   where f.jogador_id = p_jogador and f.pista = p_pista and f.disp = p_disp
$$;

-- ---------------------------------------------------------------- grupos com senha
create or replace function public.cor_grupo_criar(p_token text, p_nome text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_nome text := regexp_replace(trim(coalesce(p_nome, '')), '\s+', ' ', 'g');
  v_cod text; v_sal text := replace(gen_random_uuid()::text, '-', ''); v_id uuid;
begin
  if length(v_nome) < 3 or length(v_nome) > 30 then raise exception 'O nome do grupo precisa ter de 3 a 30 caracteres.'; end if;
  if length(coalesce(p_senha, '')) < 4 or length(p_senha) > 40 then raise exception 'A senha precisa ter de 4 a 40 caracteres.'; end if;
  if exists (select 1 from public.cor_grupos where lower(nome) = lower(v_nome)) then raise exception 'Já existe um grupo com esse nome.'; end if;
  if (select count(*) from public.cor_grupos where criado_por = j.id) >= 20 then raise exception 'Você já criou 20 grupos, o máximo.'; end if;
  loop
    v_cod := 'TL-' || (select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '')
                         from generate_series(1, 4));
    exit when not exists (select 1 from public.cor_grupos where codigo = v_cod);
  end loop;
  insert into public.cor_grupos (codigo, nome, sal, senha_hash, criado_por)
  values (v_cod, v_nome, v_sal, public._cor_hash(v_sal || p_senha), j.id) returning id into v_id;
  insert into public.cor_membros (grupo_id, jogador_id) values (v_id, j.id);
  return jsonb_build_object('codigo', v_cod, 'nome', v_nome);
end $$;

create or replace function public.cor_grupo_entrar(p_token text, p_codigo text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_ip text := public._cor_ip();
  v_cod text := upper(regexp_replace(trim(coalesce(p_codigo, '')), '^TL-?', 'TL-', 'i'));
  g public.cor_grupos;
begin
  if (select count(*) from public.cor_tentativas where jogador_id = j.id and quando > now() - interval '15 minutes') >= 5
     or (v_ip is not null and (select count(*) from public.cor_tentativas where ip = v_ip and quando > now() - interval '1 hour') >= 30) then
    raise exception 'Muitas tentativas erradas. Espere alguns minutos.';
  end if;
  select * into g from public.cor_grupos where codigo = v_cod;
  if not found or g.senha_hash <> public._cor_hash(g.sal || coalesce(p_senha, '')) then
    insert into public.cor_tentativas (jogador_id, ip) values (j.id, v_ip);
    if random() < 0.05 then delete from public.cor_tentativas where quando < now() - interval '1 day'; end if;
    -- a exceção desfaria o registro da tentativa: devolve o erro como resposta
    return jsonb_build_object('ok', false, 'erro', case when g.id is null then 'Não existe grupo com esse código.' else 'Senha errada.' end);
  end if;
  if (select count(*) from public.cor_membros where grupo_id = g.id) >= 500 then raise exception 'Esse grupo já tem 500 jogadores, o máximo.'; end if;
  insert into public.cor_membros (grupo_id, jogador_id) values (g.id, j.id) on conflict do nothing;
  return jsonb_build_object('ok', true, 'codigo', g.codigo, 'nome', g.nome);
end $$;

create or replace function public.cor_grupo_sair(p_token text, p_codigo text) returns void
language plpgsql security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  delete from public.cor_membros m using public.cor_grupos g
   where g.id = m.grupo_id and g.codigo = upper(p_codigo) and m.jogador_id = j.id;
end $$;

create or replace function public.cor_meus_grupos(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('codigo', g.codigo, 'nome', g.nome, 'criei', g.criado_por = j.id,
                                                       'membros', (select count(*) from public.cor_membros x where x.grupo_id = g.id))
                                    order by g.nome)
                     from public.cor_membros m join public.cor_grupos g on g.id = m.grupo_id where m.jogador_id = j.id), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------- permissões: a tela só chama estas funções
revoke execute on function public._cor_ip(), public._cor_hash(text), public._cor_pista(text), public._cor_jogador(text),
  public._cor_piloto(jsonb), public._cor_apelido(text), public._cor_melhores(text, text, text, timestamptz, uuid),
  public._cor_posicao(uuid, text, text, text, uuid), public._cor_posicoes(uuid, text, text) from public, anon, authenticated;
revoke execute on function public.cor_jogador_criar(text, jsonb), public.cor_jogador(text), public.cor_jogador_apelido(text, text),
  public.cor_enviar(text, jsonb), public.cor_ranking(text, text, text, text, text, text), public.cor_posicoes(text, text, text),
  public.cor_fantasma(uuid, text, text), public.cor_grupo_criar(text, text, text), public.cor_grupo_entrar(text, text, text),
  public.cor_grupo_sair(text, text), public.cor_meus_grupos(text) from public;
grant execute on function public.cor_jogador_criar(text, jsonb), public.cor_jogador(text), public.cor_jogador_apelido(text, text),
  public.cor_enviar(text, jsonb), public.cor_ranking(text, text, text, text, text, text), public.cor_posicoes(text, text, text),
  public.cor_fantasma(uuid, text, text), public.cor_grupo_criar(text, text, text), public.cor_grupo_entrar(text, text, text),
  public.cor_grupo_sair(text, text), public.cor_meus_grupos(text) to anon, authenticated;
