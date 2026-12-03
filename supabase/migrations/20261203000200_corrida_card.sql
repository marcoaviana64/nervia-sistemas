-- TurboLiga: "meu card" registrado (pedido do Marco em 03/12/2026: "para registro de tempo cada um deve ter o seu card
-- registrado e evoluir conforme joga; os outros cards podem ser para treinar e não para registro de tempo"; e "se eu entrar
-- em outro equipamento, como vou entrar no meu card?").
--
-- * Cada jogador tem UM card no servidor (o mesmo apelido do ranking), protegido por senha. Em outro aparelho ou navegador,
--   "Entrar no meu card" com apelido + senha abre uma sessão nova (cor_sessoes; só o sha256 do token fica no banco).
-- * O card evolui no servidor: experiência e nível calculados em cor_enviar (nada vem do navegador). Os atributos do card
--   dependem só do nível (iguais para todos no mesmo nível), para a competição ser justa; a aparência é escolhida pelo jogador.
-- * Só o card registrado vai ao ranking: a carta enviada pelo navegador é ignorada. As cartas do álbum (fictícias) são treino
--   e a página não envia essas corridas.
-- * Jogadores que já existiam continuam entrando pelo aparelho de sempre e são convidados a criar a senha.
-- Não toca em nenhuma tabela de outro app.

alter table public.cor_jogadores
  alter column token_hash drop not null,
  add column senha_sal  text,
  add column senha_hash text,
  add column xp         int not null default 0 check (xp between 0 and 299),
  add column nivel      int not null default 1 check (nivel between 1 and 10),
  add column corridas   int not null default 0;

-- sessões: um token por aparelho/navegador
create table public.cor_sessoes (
  token_hash text primary key,
  jogador_id uuid not null references public.cor_jogadores on delete cascade,
  ip         text,
  criado_em  timestamptz not null default now()
);
create index cor_sessoes_jogador on public.cor_sessoes (jogador_id, criado_em);
alter table public.cor_sessoes enable row level security;
revoke all on public.cor_sessoes from anon, authenticated;

-- o token de quem já joga vira a sessão daquele aparelho (continua valendo)
insert into public.cor_sessoes (token_hash, jogador_id, ip, criado_em)
select token_hash, id, ip, criado_em from public.cor_jogadores where token_hash is not null;
update public.cor_jogadores set token_hash = null where token_hash is not null;

-- tentativas separadas por tipo (senha do grupo, entrar no card, trocar a senha)
alter table public.cor_tentativas add column tipo text not null default 'grupo' check (tipo in ('grupo', 'login', 'senha'));
create index cor_tentativas_jogador on public.cor_tentativas (jogador_id, tipo, quando);

-- ---------------------------------------------------------------- auxiliares
create or replace function public._cor_jogador(p_token text) returns public.cor_jogadores
language plpgsql stable security definer set search_path = public as $$
declare j public.cor_jogadores;
begin
  if coalesce(p_token, '') !~ '^[0-9a-f]{64}$' then raise exception 'Jogador não encontrado. Entre de novo no seu card.'; end if;
  select jg.* into j from public.cor_sessoes s join public.cor_jogadores jg on jg.id = s.jogador_id
   where s.token_hash = public._cor_hash(p_token);
  if not found then raise exception 'Jogador não encontrado. Entre de novo no seu card.'; end if;
  return j;
end $$;

-- senha: sha256 repetido 2000 vezes com sal próprio (a tabela não é legível pela tela; o repetido só encarece adivinhar)
create or replace function public._cor_senha(p_sal text, p_senha text) returns text
language plpgsql immutable as $$
declare h text := p_sal || coalesce(p_senha, ''); i int;
begin
  for i in 1..2000 loop h := encode(sha256(convert_to(h || p_sal, 'UTF8')), 'hex'); end loop;
  return h;
end $$;

create or replace function public._cor_senha_valida(p text) returns void language plpgsql immutable as $$
begin
  if length(coalesce(p, '')) < 4 or length(p) > 60 then raise exception 'A senha do card precisa ter de 4 a 60 caracteres.'; end if;
end $$;

-- card do jogador: aparência escolhida por ele + atributos do nível (iguais para todos no mesmo nível)
create or replace function public._cor_carta(p_piloto jsonb, p_nivel int) returns jsonb language sql immutable as $$
  select (public._cor_piloto(coalesce(p_piloto, '{}'::jsonb)) - 'vel' - 'cur' - 'lar')
         || jsonb_build_object('vel', 70 + 2 * (p_nivel - 1), 'cur', 70 + 2 * (p_nivel - 1), 'lar', 70 + 2 * (p_nivel - 1))
$$;

create or replace function public._cor_eu(j public.cor_jogadores) returns jsonb language sql stable as $$
  select jsonb_build_object('id', j.id, 'apelido', j.apelido, 'carta', public._cor_carta(j.piloto, j.nivel),
                            'nivel', j.nivel, 'xp', j.xp, 'corridas', j.corridas, 'tem_senha', j.senha_hash is not null)
$$;

-- nova sessão (guarda no máximo 10 aparelhos por jogador; a mais antiga sai)
create or replace function public._cor_sessao_nova(p_jog uuid) returns text
language plpgsql security definer set search_path = public as $$
declare v_tok text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  insert into public.cor_sessoes (token_hash, jogador_id, ip) values (public._cor_hash(v_tok), p_jog, public._cor_ip());
  delete from public.cor_sessoes where token_hash in (
    select token_hash from public.cor_sessoes where jogador_id = p_jog order by criado_em desc offset 10);
  return v_tok;
end $$;

-- ---------------------------------------------------------------- jogador / card
drop function public.cor_jogador_criar(text, jsonb);
create or replace function public.cor_jogador_criar(p_apelido text, p_piloto jsonb, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_ap text := public._cor_apelido(p_apelido); v_id uuid; v_ip text := public._cor_ip();
        v_sal text := replace(gen_random_uuid()::text, '-', ''); j public.cor_jogadores;
begin
  perform public._cor_senha_valida(p_senha);
  if v_ip is not null and (select count(*) from public.cor_jogadores where ip = v_ip and criado_em > now() - interval '1 hour') >= 10 then
    raise exception 'Muitos jogadores criados nesta internet. Tente de novo mais tarde.';
  end if;
  if (select count(*) from public.cor_jogadores) >= 50000 then raise exception 'Cadastro de jogadores fechado no momento.'; end if;
  if exists (select 1 from public.cor_jogadores where lower(apelido) = lower(v_ap)) then
    raise exception 'Esse apelido já está em uso. Se o card é seu, use "Entrar no meu card".';
  end if;
  insert into public.cor_jogadores (apelido, piloto, ip, senha_sal, senha_hash)
  values (v_ap, public._cor_piloto(p_piloto) - 'vel' - 'cur' - 'lar', v_ip, v_sal, public._cor_senha(v_sal, p_senha))
  returning * into j;
  return public._cor_eu(j) || jsonb_build_object('token', public._cor_sessao_nova(j.id));   -- o token só volta aqui
end $$;

create or replace function public.cor_jogador(p_token text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  return public._cor_eu(public._cor_jogador(p_token));
end $$;

-- entrar no card em outro aparelho: apelido + senha. Erros voltam como resposta (a exceção desfaria a tentativa gravada).
create or replace function public.cor_entrar(p_apelido text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j public.cor_jogadores; v_ip text := public._cor_ip();
begin
  select * into j from public.cor_jogadores where lower(apelido) = lower(regexp_replace(trim(coalesce(p_apelido, '')), '\s+', ' ', 'g'));
  if (j.id is not null and (select count(*) from public.cor_tentativas
                             where jogador_id = j.id and tipo = 'login' and quando > now() - interval '15 minutes') >= 5)
     or (v_ip is not null and (select count(*) from public.cor_tentativas where ip = v_ip and quando > now() - interval '1 hour') >= 30) then
    return jsonb_build_object('ok', false, 'erro', 'Muitas tentativas erradas. Espere 15 minutos.');
  end if;
  if j.id is not null and j.senha_hash is null then
    return jsonb_build_object('ok', false, 'erro', 'Esse card ainda não tem senha. No aparelho em que ele foi criado, use "criar a senha do card" e tente de novo.');
  end if;
  if j.id is null or j.senha_hash <> public._cor_senha(j.senha_sal, p_senha) then
    insert into public.cor_tentativas (jogador_id, ip, tipo) values (j.id, v_ip, 'login');
    if random() < 0.05 then delete from public.cor_tentativas where quando < now() - interval '1 day'; end if;
    return jsonb_build_object('ok', false, 'erro', 'Apelido ou senha errados.');
  end if;
  return jsonb_build_object('ok', true) || public._cor_eu(j) || jsonb_build_object('token', public._cor_sessao_nova(j.id));
end $$;

-- criar a senha (card antigo) ou trocar (com a senha atual; os outros aparelhos saem)
create or replace function public.cor_senha(p_token text, p_nova text, p_atual text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token); v_sal text := replace(gen_random_uuid()::text, '-', '');
begin
  perform public._cor_senha_valida(p_nova);
  if j.senha_hash is not null then
    if (select count(*) from public.cor_tentativas where jogador_id = j.id and tipo = 'senha' and quando > now() - interval '15 minutes') >= 5 then
      return jsonb_build_object('ok', false, 'erro', 'Muitas tentativas erradas. Espere 15 minutos.');
    end if;
    if j.senha_hash <> public._cor_senha(j.senha_sal, p_atual) then
      insert into public.cor_tentativas (jogador_id, ip, tipo) values (j.id, public._cor_ip(), 'senha');
      return jsonb_build_object('ok', false, 'erro', 'A senha atual está errada.');
    end if;
    delete from public.cor_sessoes where jogador_id = j.id and token_hash <> public._cor_hash(p_token);
  end if;
  update public.cor_jogadores set senha_sal = v_sal, senha_hash = public._cor_senha(v_sal, p_nova) where id = j.id;
  return jsonb_build_object('ok', true);
end $$;

-- sair do card neste aparelho
create or replace function public.cor_sair(p_token text) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from public.cor_sessoes where token_hash = public._cor_hash(coalesce(p_token, ''));
end $$;

-- aparência do card (os atributos vêm do nível)
create or replace function public.cor_carta_salvar(p_token text, p_piloto jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j public.cor_jogadores := public._cor_jogador(p_token);
begin
  update public.cor_jogadores set piloto = public._cor_piloto(p_piloto) - 'vel' - 'cur' - 'lar' where id = j.id returning * into j;
  return public._cor_eu(j);
end $$;

-- ---------------------------------------------------------------- corrida (igual à anterior; a carta e a experiência vêm do servidor)
create or replace function public.cor_enviar(p_token text, p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_comp numeric := public._cor_pista(p ->> 'pista');
  v_disp text := p ->> 'disp';
  v_voltas numeric[]; v_val boolean[]; v_set numeric[];
  v_melhor numeric; v_total numeric; i int; n int; x jsonb; d numeric; d0 numeric; lado numeric;
  v_pil jsonb := public._cor_carta(j.piloto, j.nivel);
  v_gh public.cor_fantasmas; v_novo_gh boolean := false;
  v_ganho int; v_xp int; v_nv int; v_subiu boolean;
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
    if v_voltas[i] is null or v_voltas[i] < 30 or v_voltas[i] > 600 then raise exception 'Corrida recusada: tempo de volta impossível.'; end if;
    if v_val[i] and (v_melhor is null or v_voltas[i] < v_melhor) then v_melhor := v_voltas[i]; end if;
  end loop;
  if v_val[1] and v_val[2] and v_val[3] then v_total := v_voltas[1] + v_voltas[2] + v_voltas[3]; end if;

  if v_melhor is not null then
    if jsonb_typeof(p -> 'setores') <> 'array' or jsonb_array_length(p -> 'setores') <> 3 then raise exception 'Corrida inválida.'; end if;
    begin
      select array_agg(e::numeric order by o) into v_set from jsonb_array_elements_text(p -> 'setores') with ordinality t(e, o);
    exception when others then raise exception 'Corrida inválida.';
    end;
    if v_set[1] <= 0 or v_set[2] <= 0 or v_set[3] <= 0 or abs(v_set[1] + v_set[2] + v_set[3] - v_melhor) > 0.05 then
      raise exception 'Corrida recusada: os setores não batem com a volta.';
    end if;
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

  -- experiência: 20 por corrida, 60 com volta válida, +40 no recorde pessoal; 300 = um nível (até o 10)
  v_ganho := case when v_melhor is null then 20 else 60 end + case when v_novo_gh then 40 else 0 end;
  v_xp := j.xp + v_ganho; v_nv := j.nivel;
  while v_xp >= 300 and v_nv < 10 loop v_xp := v_xp - 300; v_nv := v_nv + 1; end loop;
  if v_nv >= 10 then v_xp := least(v_xp, 299); end if;
  v_subiu := v_nv > j.nivel;
  update public.cor_jogadores set ultimo_envio = now(), xp = v_xp, nivel = v_nv, corridas = corridas + 1 where id = j.id
  returning * into j;

  return jsonb_build_object('ok', true, 'volta', v_melhor, 'total', v_total, 'recorde_pessoal', v_novo_gh,
                            'xp_ganho', v_ganho, 'subiu', v_subiu,
                            'eu', public._cor_eu(j),
                            'posicoes', public._cor_posicoes(j.id, p ->> 'pista', 'volta'));
end $$;

-- grupos: as tentativas de senha do grupo contam separadas das de entrar no card
create or replace function public.cor_grupo_entrar(p_token text, p_codigo text, p_senha text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  j public.cor_jogadores := public._cor_jogador(p_token);
  v_ip text := public._cor_ip();
  v_cod text := upper(regexp_replace(trim(coalesce(p_codigo, '')), '^TL-?', 'TL-', 'i'));
  g public.cor_grupos;
begin
  if (select count(*) from public.cor_tentativas where jogador_id = j.id and tipo = 'grupo' and quando > now() - interval '15 minutes') >= 5
     or (v_ip is not null and (select count(*) from public.cor_tentativas where ip = v_ip and quando > now() - interval '1 hour') >= 30) then
    raise exception 'Muitas tentativas erradas. Espere alguns minutos.';
  end if;
  select * into g from public.cor_grupos where codigo = v_cod;
  if not found or g.senha_hash <> public._cor_hash(g.sal || coalesce(p_senha, '')) then
    insert into public.cor_tentativas (jogador_id, ip, tipo) values (j.id, v_ip, 'grupo');
    if random() < 0.05 then delete from public.cor_tentativas where quando < now() - interval '1 day'; end if;
    return jsonb_build_object('ok', false, 'erro', case when g.id is null then 'Não existe grupo com esse código.' else 'Senha errada.' end);
  end if;
  if (select count(*) from public.cor_membros where grupo_id = g.id) >= 500 then raise exception 'Esse grupo já tem 500 jogadores, o máximo.'; end if;
  insert into public.cor_membros (grupo_id, jogador_id) values (g.id, j.id) on conflict do nothing;
  return jsonb_build_object('ok', true, 'codigo', g.codigo, 'nome', g.nome);
end $$;

-- ---------------------------------------------------------------- permissões
revoke execute on function public._cor_senha(text, text), public._cor_senha_valida(text), public._cor_carta(jsonb, int),
  public._cor_eu(public.cor_jogadores), public._cor_sessao_nova(uuid) from public, anon, authenticated;
revoke execute on function public.cor_jogador_criar(text, jsonb, text), public.cor_entrar(text, text), public.cor_senha(text, text, text),
  public.cor_sair(text), public.cor_carta_salvar(text, jsonb) from public;
grant execute on function public.cor_jogador_criar(text, jsonb, text), public.cor_entrar(text, text), public.cor_senha(text, text, text),
  public.cor_sair(text), public.cor_carta_salvar(text, jsonb) to anon, authenticated;
