-- Confirmação de presença em festas (pedido do Marco em 15/12/2026: 2º aniversário da Marina, 17/01/2027,
-- lista do salão fechando em 25/12). Uso PESSOAL, fora da Plataforma (como a TurboLiga): página pública
-- site/marina/ sem login e lista em site/marina/respostas.html só para a equipe Nervia (admin).
-- Prefixo fes_. Genérico por evento (fes_eventos), para reaproveitar em outras festas.
--   * fes_eventos: um por festa (slug, título, quando, onde, prazo = último dia para responder, fim do dia de Brasília).
--   * fes_respostas: uma por família (WhatsApp só dígitos, único por evento): responder de novo com o mesmo
--     WhatsApp ATUALIZA a resposta (o convidado corrige sem duplicar). IP e navegador só para conter abuso.
--   * Sem leitura pela tela (RLS sem policy + revoke): o convidado só grava por fes_confirmar (anon), até o prazo,
--     no máximo 10 envios por hora por IP; a lista só pela fes_respostas_ler (admin).

create table if not exists public.fes_eventos (
  slug    text primary key check (slug ~ '^[a-z0-9-]{3,40}$'),
  titulo  text not null,
  quando  timestamptz not null,
  onde    text not null default '',
  prazo   date not null,
  ativo   boolean not null default true,
  criado_em timestamptz not null default now()
);

create table if not exists public.fes_respostas (
  id         bigint generated always as identity primary key,
  evento     text not null references public.fes_eventos (slug),
  nome       text not null check (length(nome) between 2 and 80),
  whatsapp   text not null check (whatsapp ~ '^[0-9]{10,13}$'),
  vai        boolean not null,
  adultos    int not null default 0 check (adultos between 0 and 20),
  criancas   jsonb not null default '[]'::jsonb,   -- [{"idade": 4}, …] (idade em anos, 0 = menos de 1 ano)
  recado     text not null default '' check (length(recado) <= 300),
  ip         text,
  navegador  text,
  envios     int not null default 1,
  criado_em  timestamptz not null default now(),
  alterado_em timestamptz not null default now(),
  unique (evento, whatsapp)
);
create index if not exists fes_respostas_ip on public.fes_respostas (ip, alterado_em);

create table if not exists public.fes_envios (
  id bigint generated always as identity primary key,
  ip text, em timestamptz not null default now()
);
create index if not exists fes_envios_ip on public.fes_envios (ip, em);

alter table public.fes_eventos enable row level security;
alter table public.fes_respostas enable row level security;
alter table public.fes_envios enable row level security;
revoke all on public.fes_eventos, public.fes_respostas, public.fes_envios from anon, authenticated;

-- O convidado responde (sem login).
create or replace function public.fes_confirmar(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_ev public.fes_eventos; v_h jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
        v_ip text; v_nav text; v_nome text; v_zap text; v_vai boolean; v_adu int; v_cri jsonb := '[]'::jsonb;
        v_recado text; c jsonb; v_idade int; v_novo boolean;
begin
  if coalesce(p ->> 'site', '') <> '' then return jsonb_build_object('ok', true); end if;  -- campo escondido (robô)
  select * into v_ev from public.fes_eventos where slug = p ->> 'evento' and ativo;
  if not found then raise exception 'Festa não encontrada.'; end if;
  if (now() at time zone 'America/Sao_Paulo')::date > v_ev.prazo then
    raise exception 'O prazo para confirmar terminou em %. Fale direto com a família.', to_char(v_ev.prazo, 'DD/MM');
  end if;
  v_ip := coalesce(v_h ->> 'cf-connecting-ip', v_h ->> 'x-real-ip', nullif(trim(split_part(v_h ->> 'x-forwarded-for', ',', 1)), ''));
  v_nav := left(v_h ->> 'user-agent', 300);
  if v_ip is not null and (select count(*) from public.fes_envios where ip = v_ip and em > now() - interval '1 hour') >= 10 then
    raise exception 'Muitas respostas deste aparelho. Tente de novo mais tarde.';
  end if;
  v_nome := regexp_replace(trim(coalesce(p ->> 'nome', '')), '\s+', ' ', 'g');
  if length(v_nome) < 2 or length(v_nome) > 80 then raise exception 'Escreva o seu nome.'; end if;
  v_zap := regexp_replace(coalesce(p ->> 'whatsapp', ''), '\D', '', 'g');
  if length(v_zap) in (10, 11) then v_zap := '55' || v_zap; end if;
  if v_zap !~ '^55[0-9]{10,11}$' then raise exception 'Informe o WhatsApp com DDD.'; end if;
  if p ->> 'vai' not in ('true', 'false') then raise exception 'Diga se vai ou não.'; end if;
  v_vai := (p ->> 'vai')::boolean;
  v_recado := left(trim(coalesce(p ->> 'recado', '')), 300);
  if v_vai then
    v_adu := coalesce((p ->> 'adultos')::int, 0);
    if v_adu < 0 or v_adu > 20 then raise exception 'Número de adultos inválido.'; end if;
    if jsonb_typeof(coalesce(p -> 'criancas', '[]')) <> 'array' or jsonb_array_length(coalesce(p -> 'criancas', '[]')) > 15 then
      raise exception 'Lista de crianças inválida.';
    end if;
    for c in select * from jsonb_array_elements(coalesce(p -> 'criancas', '[]')) loop
      v_idade := (c ->> 'idade')::int;
      if v_idade is null or v_idade < 0 or v_idade > 17 then raise exception 'Informe a idade de cada criança (0 a 17 anos).'; end if;
      v_cri := v_cri || jsonb_build_array(jsonb_build_object('idade', v_idade));
    end loop;
    if v_adu + jsonb_array_length(v_cri) = 0 then raise exception 'Informe quantas pessoas vão.'; end if;
  else
    v_adu := 0;
  end if;
  delete from public.fes_envios where em < now() - interval '2 days';
  insert into public.fes_envios (ip) values (v_ip);
  insert into public.fes_respostas as r (evento, nome, whatsapp, vai, adultos, criancas, recado, ip, navegador)
  values (v_ev.slug, v_nome, v_zap, v_vai, v_adu, v_cri, v_recado, v_ip, v_nav)
  on conflict (evento, whatsapp) do update
    set nome = excluded.nome, vai = excluded.vai, adultos = excluded.adultos, criancas = excluded.criancas,
        recado = excluded.recado, ip = excluded.ip, navegador = excluded.navegador,
        envios = r.envios + 1, alterado_em = now()
  returning (xmax = 0) into v_novo;
  return jsonb_build_object('ok', true, 'atualizada', not v_novo);
end $$;
revoke all on function public.fes_confirmar(jsonb) from public;
grant execute on function public.fes_confirmar(jsonb) to anon, authenticated;

-- Lista para a família (só a equipe Nervia, pelo login da Área do Cliente).
create or replace function public.fes_respostas_ler(p_evento text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.eh_admin() then raise exception 'Somente a equipe Nervia vê as respostas.'; end if;
  return jsonb_build_object(
    'evento', (select to_jsonb(e) from public.fes_eventos e where slug = p_evento),
    'respostas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'whatsapp', whatsapp, 'vai', vai,
        'adultos', adultos, 'criancas', criancas, 'recado', recado, 'envios', envios, 'criado_em', criado_em,
        'alterado_em', alterado_em) order by vai desc, lower(nome)) from public.fes_respostas where evento = p_evento), '[]'::jsonb));
end $$;
revoke all on function public.fes_respostas_ler(text) from public, anon;
grant execute on function public.fes_respostas_ler(text) to authenticated;

insert into public.fes_eventos (slug, titulo, quando, onde, prazo)
values ('marina-2', '2º aniversário da Marina', '2027-01-17 15:00:00-03',
        'Condomínio Grand Valley, salão de festas · Rua Alcides Lima, 6, Freguesia, Rio de Janeiro', '2026-12-25')
on conflict (slug) do nothing;
