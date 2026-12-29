-- Monitor de Links 1.6: aparelhos monitorados pelo IP (pedido do Marco em 29/12/2026): câmera, gravador, access point,
-- impressora, servidor… com IP reservado na rede do local.
--
-- Como funciona: a equipe Nervia cadastra o aparelho no roteador (nome, IP, tipo). O script "nervia-estado" manda o
-- estado, como antes; a resposta da mon_estado agora traz a lista dos aparelhos, o roteador faz ping em cada um e manda
-- o resultado pela mon_ping (mesmo token). A lista vem do cadastro: incluir ou trocar um aparelho não exige colar o
-- script de novo. O script da 1.5 continua valendo (ignora a resposta).
-- Fora do ar = 2 minutos seguidos sem resposta (início = o 1º). Aviso por e-mail com 5 min e na volta, para os mesmos
-- destinatários das quedas (mon_avisos_destinos); dá para desligar por aparelho (avisar = false).
-- As quedas de aparelho ficam em tabela própria: não entram nas quedas de link nem no relatório da operadora.
-- Roteador sem contato (ou script parado) = "sem informação" (ultimo_em velho), nunca "fora do ar", e não gera aviso.

create table if not exists public.mon_aparelhos (
  id             bigint generated always as identity primary key,
  equipamento_id uuid not null references public.mon_equipamentos on delete cascade,
  nome           text not null check (length(btrim(nome)) between 1 and 60),
  ip             inet not null check (family(ip) = 4 and masklen(ip) = 32
                   and (ip <<= '10.0.0.0/8' or ip <<= '172.16.0.0/12' or ip <<= '192.168.0.0/16')),
  tipo           text not null default 'outro' check (tipo in ('camera', 'gravador', 'access_point', 'switch', 'impressora', 'servidor', 'relogio', 'telefone', 'outro')),
  ativo          boolean not null default true,
  avisar         boolean not null default true,
  -- do servidor (a tela não altera)
  status         text not null default 'sem_dados' check (status in ('sem_dados', 'ok', 'fora')),
  status_desde   timestamptz,
  ultimo_em      timestamptz,
  falhas         int not null default 0,
  falha_desde    timestamptz,
  criado_em      timestamptz not null default now(),
  unique (equipamento_id, ip)
);

create table if not exists public.mon_aparelho_quedas (
  id               bigint generated always as identity primary key,
  aparelho_id      bigint not null references public.mon_aparelhos on delete cascade,
  inicio           timestamptz not null,
  fim              timestamptz,
  aviso_inicio_em  timestamptz,
  aviso_fim_em     timestamptz,
  aviso_tentativas int not null default 0
);
create unique index if not exists mon_aparelho_quedas_aberta on public.mon_aparelho_quedas (aparelho_id) where fim is null;
create index if not exists mon_aparelho_quedas_inicio on public.mon_aparelho_quedas (aparelho_id, inicio desc);

alter table public.mon_aparelhos enable row level security;
alter table public.mon_aparelho_quedas enable row level security;
revoke all on public.mon_aparelhos, public.mon_aparelho_quedas from anon, authenticated;
grant select, delete on public.mon_aparelhos to authenticated;
grant insert (equipamento_id, nome, ip, tipo, ativo, avisar), update (nome, ip, tipo, ativo, avisar) on public.mon_aparelhos to authenticated;
grant select on public.mon_aparelho_quedas to authenticated;
drop policy if exists mon_aparelhos_ler on public.mon_aparelhos;
create policy mon_aparelhos_ler on public.mon_aparelhos for select using ((select public.mon_pode_ver_equip(equipamento_id)));
drop policy if exists mon_aparelhos_admin on public.mon_aparelhos;
create policy mon_aparelhos_admin on public.mon_aparelhos for all using ((select public.eh_admin())) with check ((select public.eh_admin()));
drop policy if exists mon_aparelho_quedas_ler on public.mon_aparelho_quedas;
create policy mon_aparelho_quedas_ler on public.mon_aparelho_quedas for select using (aparelho_id in (select id from public.mon_aparelhos));

-- último resultado de ping recebido (limite de 1 envio a cada 20 s); sem grant: não vai para a tela
alter table public.mon_estado_atual add column if not exists ping_em timestamptz;

-- ---------------------------------------------------------------- cadastro: limite, recomeço e auditoria
create or replace function public.mon_aparelhos_regras() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.nome := btrim(new.nome);
  if new.ativo and (tg_op = 'INSERT' or not old.ativo) then
    -- 20 aparelhos × até 1,5 s de ping cabem no ciclo de 1 minuto do roteador
    perform pg_advisory_xact_lock(hashtextextended('mon_aparelhos:' || new.equipamento_id::text, 0));
    if (select count(*) from public.mon_aparelhos where equipamento_id = new.equipamento_id and ativo and id is distinct from new.id) >= 20 then
      raise exception 'Este roteador já tem 20 aparelhos monitorados, o máximo por roteador.';
    end if;
  end if;
  -- outro IP, ou aparelho desligado/religado no monitor: a situação recomeça e a queda aberta é encerrada sem aviso de volta
  if tg_op = 'UPDATE' and (new.ip is distinct from old.ip or new.ativo is distinct from old.ativo) then
    new.status := 'sem_dados'; new.status_desde := null; new.ultimo_em := null; new.falhas := 0; new.falha_desde := null;
    update public.mon_aparelho_quedas set fim = now(), aviso_fim_em = now() where aparelho_id = new.id and fim is null;
  end if;
  return new;
end $$;
drop trigger if exists mon_aparelhos_regras on public.mon_aparelhos;
create trigger mon_aparelhos_regras before insert or update of nome, ip, tipo, ativo, avisar on public.mon_aparelhos
  for each row execute function public.mon_aparelhos_regras();

create or replace function public.auditar_mon_aparelhos() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record := coalesce(new, old); v_det jsonb;
begin
  v_det := jsonb_build_object('aparelho', r.nome, 'aparelho_id', r.id, 'ip', host(r.ip), 'tipo', r.tipo,
    'equipamento', (select nome from public.mon_equipamentos where id = r.equipamento_id), 'equipamento_id', r.equipamento_id);
  if tg_op = 'UPDATE' then
    if (new.nome, new.ip, new.tipo, new.ativo, new.avisar) is not distinct from (old.nome, old.ip, old.tipo, old.ativo, old.avisar) then return r; end if;
    v_det := v_det || jsonb_build_object(
      'antes', jsonb_build_object('nome', old.nome, 'ip', host(old.ip), 'tipo', old.tipo, 'ativo', old.ativo, 'avisar', old.avisar),
      'depois', jsonb_build_object('nome', new.nome, 'ip', host(new.ip), 'tipo', new.tipo, 'ativo', new.ativo, 'avisar', new.avisar));
  end if;
  perform public.auditar(case tg_op when 'INSERT' then 'monitor_aparelho_criado' when 'DELETE' then 'monitor_aparelho_excluido' else 'monitor_aparelho_alterado' end, null, v_det);
  return r;
end $$;
drop trigger if exists auditoria_mon_aparelhos on public.mon_aparelhos;
create trigger auditoria_mon_aparelhos after insert or delete or update of nome, ip, tipo, ativo, avisar on public.mon_aparelhos
  for each row execute function public.auditar_mon_aparelhos();

-- ---------------------------------------------------------------- mon_estado: igual à da 1.5, mais a lista na resposta
create or replace function public.mon_estado(p_token text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  e public.mon_equipamentos; a public.mon_estado_atual; it jsonb; v_portas jsonb := '[]'; v_traf jsonb := '[]'; v_cont jsonb := '{}';
  v_seg numeric; v_k text; v_i text; v_id text; v_rx numeric; v_tx numeric; v_arx numeric; v_atx numeric; v_brx bigint; v_btx bigint; v_disp int; v_aps text;
begin
  if p_token is null or length(p_token) < 32 then raise exception 'token inválido'; end if;
  select * into e from public.mon_equipamentos where token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex') and ativo;
  if not found then raise exception 'token inválido ou equipamento inativo'; end if;
  if jsonb_typeof(p_dados -> 'portas') is distinct from 'array' or jsonb_array_length(p_dados -> 'portas') > 64
     or jsonb_typeof(p_dados -> 'wan') is distinct from 'array' or jsonb_array_length(p_dados -> 'wan') > 8 then
    raise exception 'dados inválidos';
  end if;
  -- um envio por vez e no máximo 1 a cada 20 s por equipamento (contagem própria: não interfere na mon_registrar)
  perform pg_advisory_xact_lock(hashtextextended('mon_estado:' || e.id::text, 0));
  select * into a from public.mon_estado_atual where equipamento_id = e.id;
  if a.em > now() - interval '20 seconds' then return jsonb_build_object('ok', false, 'motivo', 'cedo'); end if;
  v_seg := extract(epoch from now() - a.em);

  for it in select * from jsonb_array_elements(p_dados -> 'portas') loop
    continue when coalesce(it ->> 'n', '') = '';
    v_portas := v_portas || jsonb_build_array(jsonb_build_object('n', left(it ->> 'n', 40), 'd', left(coalesce(it ->> 'd', ''), 20),
      'r', coalesce(it ->> 'r', '') = 'true', 'x', coalesce(it ->> 'x', '') = 'true', 'v', left(coalesce(it ->> 'v', ''), 20)));
  end loop;

  for it in select * from jsonb_array_elements(p_dados -> 'wan') loop
    v_k := coalesce(it ->> 'k', ''); v_i := left(coalesce(it ->> 'i', ''), 40); v_id := v_k || '|' || v_i;
    continue when v_k !~ '^[a-z0-9_-]{1,30}$' or v_cont ? v_id;
    -- o RouterOS pode separar os milhares com espaço
    v_rx := case when replace(it ->> 'rx', ' ', '') ~ '^\d{1,20}$' then replace(it ->> 'rx', ' ', '')::numeric end;
    v_tx := case when replace(it ->> 'tx', ' ', '') ~ '^\d{1,20}$' then replace(it ->> 'tx', ' ', '')::numeric end;
    continue when v_rx is null or v_tx is null;
    v_cont := v_cont || jsonb_build_object(v_id, jsonb_build_object('rx', v_rx, 'tx', v_tx));
    v_arx := (a.contadores -> v_id ->> 'rx')::numeric; v_atx := (a.contadores -> v_id ->> 'tx')::numeric;
    v_brx := null; v_btx := null;
    -- sem envio anterior, parado há mais de 10 min ou contador zerado (o roteador reiniciou): espera o próximo envio
    if v_arx is not null and v_seg <= 600 and v_rx >= v_arx and v_tx >= v_atx
       and greatest(v_rx - v_arx, v_tx - v_atx) * 8 / v_seg < 1e11 then
      v_brx := round((v_rx - v_arx) * 8 / v_seg); v_btx := round((v_tx - v_atx) * 8 / v_seg);
      insert into public.mon_trafego (equipamento_id, chave, rx_bps, tx_bps) values (e.id, v_k, v_brx, v_btx) on conflict do nothing;
    end if;
    v_traf := v_traf || jsonb_build_array(jsonb_build_object('k', v_k, 'i', v_i, 'rx', v_brx, 'tx', v_btx));
  end loop;

  -- sem servidor DHCP no roteador não dá para contar os aparelhos
  v_disp := case when coalesce(p_dados ->> 'dhcp', '') ~ '^[1-9]\d{0,3}$' and coalesce(p_dados ->> 'disp', '') ~ '^\d{1,6}$' then (p_dados ->> 'disp')::int end;
  insert into public.mon_estado_atual as x (equipamento_id, em, portas, trafego, dispositivos, contadores)
  values (e.id, now(), v_portas, v_traf, v_disp, v_cont)
  on conflict (equipamento_id) do update set em = excluded.em, portas = excluded.portas, trafego = excluded.trafego,
    dispositivos = excluded.dispositivos, contadores = excluded.contadores;
  -- 1.6: a resposta leva a lista dos aparelhos para o roteador testar (o script antigo ignora a resposta)
  select string_agg(p.id || '=' || host(p.ip), ';' order by p.id) into v_aps from public.mon_aparelhos p where p.equipamento_id = e.id and p.ativo;
  return jsonb_build_object('ok', true, 'portas', jsonb_array_length(v_portas), 'links', jsonb_array_length(v_traf))
    || case when v_aps is null then '{}'::jsonb else jsonb_build_object('aparelhos', 'aps:' || v_aps || ';fim') end;
end $$;

-- ---------------------------------------------------------------- resultado dos pings (chamado pelo roteador)
create or replace function public.mon_ping(p_token text, p_dados jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare e public.mon_equipamentos; p public.mon_aparelhos; it jsonb; n int := 0;
begin
  if p_token is null or length(p_token) < 32 then raise exception 'token inválido'; end if;
  select * into e from public.mon_equipamentos where token_hash = encode(sha256(convert_to(p_token, 'UTF8')), 'hex') and ativo;
  if not found then raise exception 'token inválido ou equipamento inativo'; end if;
  if jsonb_typeof(p_dados -> 'a') is distinct from 'array' or jsonb_array_length(p_dados -> 'a') > 40 then raise exception 'dados inválidos'; end if;
  update public.mon_estado_atual set ping_em = now() where equipamento_id = e.id and (ping_em is null or ping_em <= now() - interval '20 seconds');
  if not found then return jsonb_build_object('ok', false, 'motivo', 'cedo'); end if;

  for it in select * from jsonb_array_elements(p_dados -> 'a') loop
    continue when coalesce(it ->> 'id', '') !~ '^\d{1,15}$' or coalesce(it ->> 'ok', '') !~ '^\d{1,3}$';
    select * into p from public.mon_aparelhos where id = (it ->> 'id')::bigint and equipamento_id = e.id and ativo for update;
    continue when not found;
    -- ficou mais de 5 min sem medir (roteador sem contato, script parado): não se sabe o que houve, a contagem recomeça
    if p.ultimo_em is null or p.ultimo_em < now() - interval '5 minutes' then
      p.falhas := 0; p.falha_desde := null;
      if p.status = 'ok' then p.status := 'sem_dados'; end if;
    end if;
    if (it ->> 'ok')::int > 0 then
      if p.status <> 'ok' then p.status_desde := now(); end if;
      p.status := 'ok'; p.falhas := 0; p.falha_desde := null;
      update public.mon_aparelho_quedas set fim = now() where aparelho_id = p.id and fim is null;
    else
      p.falhas := p.falhas + 1; p.falha_desde := coalesce(p.falha_desde, now());
      if p.falhas >= 2 and p.status <> 'fora' then
        p.status := 'fora'; p.status_desde := p.falha_desde;
        insert into public.mon_aparelho_quedas (aparelho_id, inicio) values (p.id, p.falha_desde) on conflict do nothing;
      end if;
    end if;
    update public.mon_aparelhos set status = p.status, status_desde = p.status_desde, ultimo_em = now(), falhas = p.falhas, falha_desde = p.falha_desde where id = p.id;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'aparelhos', n);
end $$;
revoke execute on function public.mon_ping(text, jsonb) from public;
grant execute on function public.mon_ping(text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------- fila dos avisos de aparelho
create or replace function public._mon_aparelhos_fila(p_min int default 5)
returns table (queda_id bigint, evento text, tipo text, inicio timestamptz, fim timestamptz, local_id uuid, local text, cliente text,
  equipamento text, link text, operadora text, aparelho_tipo text, ip text, emails text[])
language sql stable security definer set search_path = public as $$
  select q.id, case when q.fim is null then 'caiu' else 'voltou' end, 'aparelho', q.inicio, q.fim, lo.id, lo.nome, lo.cliente, e.nome,
    p.nome, '', p.tipo, host(p.ip),
    array(select distinct d.email from public.mon_avisos_destinos d where d.local_id is null or d.local_id = lo.id order by 1)
  from public.mon_aparelho_quedas q
  join public.mon_aparelhos p on p.id = q.aparelho_id
  join public.mon_equipamentos e on e.id = p.equipamento_id
  join public.mon_locais lo on lo.id = e.local_id
  where e.ativo and lo.ativo and p.ativo and p.avisar and q.aviso_tentativas < 3
    and ((q.fim is null and q.aviso_inicio_em is null and q.inicio <= now() - make_interval(mins => p_min)
          and p.ultimo_em > now() - interval '5 minutes')   -- sem medição recente não se afirma que está fora do ar
      or (q.fim > now() - interval '1 day' and q.aviso_inicio_em is not null and q.aviso_fim_em is null))
    and exists (select 1 from public.mon_avisos_destinos d where d.local_id is null or d.local_id = lo.id)
  order by q.inicio
  limit 50
$$;
revoke execute on function public._mon_aparelhos_fila(int) from public, anon, authenticated;

create or replace function public.mon_aparelhos_pendentes(p_min int default 5) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(f)), '[]'::jsonb) from public._mon_aparelhos_fila(p_min) f
$$;
revoke execute on function public.mon_aparelhos_pendentes(int) from public, anon, authenticated;

create or replace function public.mon_aparelho_aviso_marcar(p_ids bigint[], p_evento text, p_ok boolean) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if p_evento not in ('caiu', 'voltou') then raise exception 'evento inválido'; end if;
  if p_ok then
    update public.mon_aparelho_quedas set aviso_tentativas = 0,
      aviso_inicio_em = case when p_evento = 'caiu' then now() else aviso_inicio_em end,
      aviso_fim_em    = case when p_evento = 'voltou' then now() else aviso_fim_em end
     where id = any(p_ids);
  else
    update public.mon_aparelho_quedas set aviso_tentativas = aviso_tentativas + 1 where id = any(p_ids);
  end if;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.mon_aparelho_aviso_marcar(bigint[], text, boolean) from public, anon, authenticated;

create or replace function public.mon_avisos_tem() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public._mon_avisos_fila()) or exists (select 1 from public._mon_eventos_fila())
      or exists (select 1 from public._mon_aparelhos_fila())
$$;
revoke execute on function public.mon_avisos_tem() from public, anon, authenticated;

-- limpeza diária: igual à da 1.5, mais as quedas de aparelho (1 ano)
create or replace function public.mon_limpar() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from public.mon_amostras where em < now() - interval '15 days';
  get diagnostics n = row_count;
  delete from public.mon_eventos where em < now() - interval '1 year';
  delete from public.mon_trafego where em < now() - interval '15 days';
  delete from public.mon_aparelho_quedas where fim < now() - interval '1 year';
  return n;
end $$;
revoke execute on function public.mon_limpar() from public, anon, authenticated;
